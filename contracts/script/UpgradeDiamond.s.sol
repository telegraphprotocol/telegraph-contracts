// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import "./DeployProd.s.sol";
import "./SafeTx.sol";
import "./UpgradeGuard.sol";
import "../evm/facets/RevenueFacet.sol";
import "../evm/facets/EntitlementFacet.sol";
import "../evm/facets/core/DiamondProxyInit.sol";
import "../evm/facets/core/BlsKeyBackfillInit.sol";

/**
 * @title UpgradeDiamond
 * @notice Brings a live diamond to the current code: every facet DeployProd
 *         and UpgradeToFlywheel route is redeployed, each of its selectors is
 *         Replaced (routed) or Added (new), and each routed selector the code
 *         no longer has is Removed.
 *
 * Three diamondCuts, each under Sepolia's per-transaction gas cap. The money
 * path is one of them: #277 moves protocol fees into an owed balance, and an
 * old TreasuryFacet or x402 credit path beside a new Settlement/Job/Ledger
 * facet would read those fees as free USDC (audit 2026-11-02 review). #278's
 * relays change signature, so the old ones are Removed rather than left
 * routed. All three are planned before the first is sent.
 *
 * A routed selector that is neither current nor in REMOVED stops the run: it
 * is a function nobody planned to drop. AdminImportFacet (Sepolia, open until
 * closeAdminImport) is Replaced where it is routed, never Added.
 *
 * The cuts never write the ERC-1967 slot. When it points at an ABI stub
 * (Etherscan's proxy view), the run says to refresh the stub afterwards.
 *
 * Usage:
 *   DRY_RUN=true DIAMOND_ADDRESS=0x... forge script script/UpgradeDiamond.s.sol --sig "upgrade()" --fork-url "$RPC"
 *   PRIVATE_KEY=0x... DIAMOND_ADDRESS=0x... forge script script/UpgradeDiamond.s.sol --sig "upgrade()" \
 *     --rpc-url "$RPC" --broadcast --skip-simulation --gas-estimate-multiplier 110 --slow
 * SENDER=0x... instead of PRIVATE_KEY: an unlocked account (an anvil fork with --unlocked).
 *
 * Owner is a Safe: add SAFE=<the Safe>. PRIVATE_KEY (any funded wallet) then
 * only deploys the facets and their libraries; each cut is written to
 * SAFE_TX_DIR (default safe-upgrade/) as a Safe Transaction Builder file,
 * 1-of-3.json to 3-of-3.json, for the Safe to sign and execute in that order.
 * The diamond runs mixed code between cuts, so the first file also pauses it
 * and the last unpauses it (unless it was paused already). The owner key does
 * the same around its cuts; with --slow, a cut that fails leaves it paused.
 */
contract UpgradeDiamond is DeployProd, SafeTx, UpgradeGuard {
    struct Want {
        address facet;
        bytes4[] sels;
    }

    /// Run with the ValidatorRegistryFacet cut (the last); unset under DRY_RUN.
    address internal keyInit;

    function upgrade() external {
        uint256 pk = vm.envOr("PRIVATE_KEY", uint256(0));
        _upgrade(
            vm.envAddress("DIAMOND_ADDRESS"),
            vm.envOr("DRY_RUN", false),
            pk,
            pk != 0 ? vm.addr(pk) : vm.envOr("SENDER", address(0)),
            vm.envOr("SAFE", address(0))
        );
    }

    function _upgrade(address diamond, bool dry, uint256 pk, address sender, address safe) internal {
        refuseUnsafe(diamond);
        // Before any facet is deployed: a wrong SAFE would waste every deployment.
        require(safe == address(0) || AdminFacet(diamond).owner() == safe, "UpgradeDiamond: SAFE is not the diamond's owner");
        bytes32 stub = vm.load(diamond, EIP1967_IMPLEMENTATION_SLOT);

        if (!dry) {
            if (pk != 0) vm.startBroadcast(pk);
            else vm.startBroadcast(sender);
        }
        IDiamondCut.FacetCut[][] memory cuts = _planAll(diamond, _deployAll(diamond, dry));
        if (dry) {
            _stubNote(stub);
            return;
        }
        if (safe != address(0)) {
            vm.stopBroadcast();
            _writeSafeCuts(diamond, safe, cuts);
            _stubNote(stub);
            return;
        }
        // As in the Safe files: paused while old and new facets run side by side.
        bool pause = cuts.length > 1 && !SettlementFacet(diamond).paused();
        if (pause) {
            (bool ok,) = diamond.call(_pauseCall(diamond));
            require(ok, "UpgradeDiamond: pause failed");
        }
        for (uint256 g = 0; g < cuts.length; g++) {
            (address init, bytes memory data) = _initFor(g, cuts.length);
            IDiamondCut(diamond).diamondCut(cuts[g], init, data);
        }
        if (pause) SettlementFacet(diamond).unpause();
        vm.stopBroadcast();
        require(vm.load(diamond, EIP1967_IMPLEMENTATION_SLOT) == stub, "UpgradeDiamond: the ERC-1967 slot changed");
        console.log("upgrade complete");
        _stubNote(stub);
    }

    /// The cuts leave the slot alone, but the stub there lists the old selectors.
    function _stubNote(bytes32 stub) internal pure {
        if (stub == bytes32(0)) return;
        console.log("ERC-1967 slot keeps the ABI stub", address(uint160(uint256(stub))));
        console.log("refresh the stub after the last cut: mainnet-runbook 6.1, REPLACE_STUB=<that stub>");
    }

    /// Every cut, planned before the first is sent.
    function _planAll(address diamond, Want[] memory want)
        internal
        view
        returns (IDiamondCut.FacetCut[][] memory cuts)
    {
        uint256[][] memory groups = _groups();
        cuts = new IDiamondCut.FacetCut[][](groups.length);
        for (uint256 g = 0; g < groups.length; g++) {
            cuts[g] = _plan(diamond, want, groups[g], g == 1);
        }
    }

    /// A diamond from before the pause split routes setPaused(bool), not pause().
    function _pauseCall(address diamond) internal view returns (bytes memory) {
        return IDiamondLoupe(diamond).facetAddress(SettlementFacet.pause.selector) != address(0)
            ? abi.encodeCall(SettlementFacet.pause, ())
            : abi.encodeWithSignature("setPaused(bool)", true);
    }

    function _initFor(uint256 g, uint256 n) internal view returns (address, bytes memory) {
        if (g != n - 1) return (address(0), "");
        return (keyInit, abi.encodeCall(BlsKeyBackfillInit.init, ()));
    }

    /// One Safe transaction per cut; the first pauses, the last unpauses.
    function _writeSafeCuts(address diamond, address safe, IDiamondCut.FacetCut[][] memory cuts) internal {
        bool pause = cuts.length > 1 && !SettlementFacet(diamond).paused();
        string memory dir = vm.envOr("SAFE_TX_DIR", string("safe-upgrade"));
        vm.createDir(dir, true);
        for (uint256 g = 0; g < cuts.length; g++) {
            bool first = pause && g == 0;
            bool last = pause && g == cuts.length - 1;
            bytes[] memory calls = new bytes[](1 + (first ? 1 : 0) + (last ? 1 : 0));
            uint256 k;
            if (first) calls[k++] = _pauseCall(diamond);
            (address init, bytes memory data) = _initFor(g, cuts.length);
            calls[k++] = abi.encodeCall(IDiamondCut.diamondCut, (cuts[g], init, data));
            if (last) calls[k] = abi.encodeCall(SettlementFacet.unpause, ());
            _safeFile(
                string.concat(dir, "/", vm.toString(g + 1), "-of-", vm.toString(cuts.length), ".json"),
                safe,
                diamond,
                calls
            );
        }
        console.log("facets deployed; the Safe signs and executes the files above in order");
    }

    /// run() is DeployProd's fresh deploy; this script only upgrades.
    function run() external pure override returns (address) {
        revert("UpgradeDiamond: use --sig upgrade()");
    }

    /// Indices into _deployAll, one cut each: the money path (#277), the
    /// registries and admin (with AdminImportFacet, which links their libraries,
    /// MinerLifecycleFacet beside MinerRegistryFacet, and the Removes), the rest.
    function _groups() internal pure returns (uint256[][] memory g) {
        g = new uint256[][](3);
        g[0] = _idx7(6, 7, 9, 10, 11, 2, 15);
        g[1] = new uint256[](8);
        (g[1][0], g[1][1], g[1][2], g[1][3], g[1][4], g[1][5], g[1][6], g[1][7]) = (0, 1, 3, 4, 5, 13, 18, 19);
        g[2] = new uint256[](5);
        (g[2][0], g[2][1], g[2][2], g[2][3], g[2][4]) = (8, 12, 14, 16, 17);
    }

    function _idx7(uint256 a, uint256 b, uint256 c, uint256 d, uint256 e, uint256 f, uint256 h)
        internal
        pure
        returns (uint256[] memory x)
    {
        x = new uint256[](7);
        (x[0], x[1], x[2], x[3], x[4], x[5], x[6]) = (a, b, c, d, e, f, h);
    }

    /// Facets in the order DeployProd routes them, then Pricing, Revenue, LedgerChallenge, EscrowBond,
    /// AdminImport and MinerLifecycle. Under DRY_RUN nothing is deployed and every facet is address(1).
    function _deployAll(address diamond, bool dry) internal returns (Want[] memory w) {
        w = new Want[](20);
        w[18] = _adminImport(diamond, dry); // first: a partly routed one stops the run before any deploy
        w[0] = Want(dry ? address(1) : address(new DiamondLoupeFacet()), getDiamondLoupeSelectors());
        w[1] = Want(dry ? address(1) : address(new AdminFacet()), getAdminSelectors());
        w[2] = Want(dry ? address(1) : address(new EntitlementFacet()), FacetSelectors.getEntitlementSelectors());
        w[3] = Want(dry ? address(1) : address(new ViewFacet()), getViewSelectors());
        w[4] = Want(dry ? address(1) : address(new MinerRegistryFacet()), getMinerRegistrySelectors());
        w[5] = Want(dry ? address(1) : address(new IntentRegistryFacet()), getIntentRegistrySelectors());
        w[6] = Want(dry ? address(1) : address(new LedgerFacet()), FacetSelectors.getLedgerSelectors());
        w[7] = Want(dry ? address(1) : address(new SettlementFacet()), FacetSelectors.getSettlementSelectors());
        w[8] = Want(dry ? address(1) : address(new WebSocketFacet()), getWebSocketSelectors());
        w[9] = Want(dry ? address(1) : address(new TreasuryFacet()), getTreasurySelectors());
        w[10] = Want(dry ? address(1) : address(new JobFacet()), FacetSelectors.getJobSelectors());
        w[11] = Want(dry ? address(1) : address(new WalletFacet()), getWalletSelectors());
        w[12] = Want(dry ? address(1) : address(new ValidatorRegistryFacet()), FacetSelectors.getValidatorRegistrySelectors());
        w[13] = Want(dry ? address(1) : address(new IntentCatalogFacet()), FacetSelectors.getIntentCatalogSelectors());
        w[14] = Want(dry ? address(1) : address(new PricingFacet()), getPricingSelectors());
        w[15] = Want(dry ? address(1) : address(new RevenueFacet()), FacetSelectors.getRevenueSelectors());
        w[16] = Want(dry ? address(1) : address(new LedgerChallengeFacet()), FacetSelectors.getLedgerChallengeSelectors());
        w[17] = Want(dry ? address(1) : address(new EscrowBondFacet()), FacetSelectors.getEscrowBondSelectors());
        w[19] = Want(dry ? address(1) : address(new MinerLifecycleFacet()), FacetSelectors.getMinerLifecycleSelectors());
        if (!dry) keyInit = address(new BlsKeyBackfillInit());
    }

    /// AdminImportFacet only where it is routed: a fresh copy, so its imports run
    /// the same new library code as the public registration. No selectors elsewhere.
    function _adminImport(address diamond, bool dry) internal returns (Want memory) {
        bytes4[] memory s = FacetSelectors.getAdminImportSelectors();
        uint256 n;
        for (uint256 i = 0; i < s.length; i++) {
            if (IDiamondLoupe(diamond).facetAddress(s[i]) != address(0)) n++;
        }
        if (n == 0) return Want(address(0), new bytes4[](0));
        require(n == s.length, "UpgradeDiamond: AdminImportFacet is only partly routed");
        return Want(dry ? address(1) : address(new AdminImportFacet()), s);
    }

    /// Selectors the code dropped on purpose; Removed when routed.
    function removed() public pure returns (bytes4[] memory s) {
        s = new bytes4[](8);
        s[0] = 0x4f9d719e; // testEvent() (#269)
        s[1] = 0xef0e2ff4; // setChainId(uint256) (#278)
        s[2] = 0xb12c8e1e; // registerMinerFor, pre-maxBond (#278)
        s[3] = 0x94f040c4; // updateMinerFor, pre-maxBond (#278)
        s[4] = 0x28c0a027; // registerWasmFor, pre-maxBond (#278)
        s[5] = 0x16c38b3c; // setPaused(bool), split into pause()/unpause()
        s[6] = 0xf7ae92b7; // resolveJob(address[]), replaced by uint256[] minerIds (V3)
        s[7] = 0x85da717b; // resolveJobMessage(address[]), replaced by uint256[] minerIds (V3)
    }

    /// One cut for the facets in `group`; `withRemove` also Removes the dropped selectors.
    function _plan(address diamond, Want[] memory want, uint256[] memory group, bool withRemove)
        internal
        view
        returns (IDiamondCut.FacetCut[] memory cut)
    {
        IDiamondLoupe loupe = IDiamondLoupe(diamond);
        cut = new IDiamondCut.FacetCut[](group.length * 2 + 1);
        uint256 c;
        for (uint256 gi = 0; gi < group.length; gi++) {
            c = _addReplace(loupe, want[group[gi]], cut, c);
        }
        if (withRemove) {
            bytes4[] memory rm = _removals(loupe, want);
            if (rm.length > 0) cut[c++] = IDiamondCut.FacetCut(address(0), IDiamondCut.FacetCutAction.Remove, rm);
        }
        assembly {
            mstore(cut, c)
        }
        uint256[3] memory n;
        for (uint256 i = 0; i < c; i++) {
            n[uint256(cut[i].action)] += cut[i].functionSelectors.length;
        }
        console.log("cut", group.length, "facets");
        console.log("Add", n[0]);
        console.log("Replace", n[1]);
        console.log("Remove", n[2]);
    }

    /// Appends `w`'s Add (unrouted) and Replace (routed) entries to `cut` at `c`.
    function _addReplace(IDiamondLoupe loupe, Want memory w, IDiamondCut.FacetCut[] memory cut, uint256 c)
        internal
        view
        returns (uint256)
    {
        bytes4[] memory add = new bytes4[](w.sels.length);
        bytes4[] memory rep = new bytes4[](w.sels.length);
        uint256 a;
        uint256 r;
        for (uint256 j = 0; j < w.sels.length; j++) {
            if (loupe.facetAddress(w.sels[j]) == address(0)) add[a++] = w.sels[j];
            else rep[r++] = w.sels[j];
        }
        if (a > 0) cut[c++] = IDiamondCut.FacetCut(w.facet, IDiamondCut.FacetCutAction.Add, _cutTrim(add, a));
        if (r > 0) cut[c++] = IDiamondCut.FacetCut(w.facet, IDiamondCut.FacetCutAction.Replace, _cutTrim(rep, r));
        return c;
    }

    /// Routed selectors the code no longer has; each must be in removed().
    function _removals(IDiamondLoupe loupe, Want[] memory want) internal view returns (bytes4[] memory rm) {
        bytes4[] memory gone = removed();
        IDiamondLoupe.Facet[] memory live = loupe.facets();
        rm = new bytes4[](gone.length);
        uint256 n;
        for (uint256 i = 0; i < live.length; i++) {
            for (uint256 j = 0; j < live[i].functionSelectors.length; j++) {
                bytes4 s = live[i].functionSelectors[j];
                if (_wanted(want, s)) continue;
                require(_in(gone, s), string.concat("routed selector not in the code or REMOVED: ", vm.toString(abi.encodePacked(s))));
                rm[n++] = s;
            }
        }
        rm = _cutTrim(rm, n);
    }

    function _wanted(Want[] memory want, bytes4 s) internal pure returns (bool) {
        for (uint256 i = 0; i < want.length; i++) {
            if (_in(want[i].sels, s)) return true;
        }
        return false;
    }

    function _in(bytes4[] memory a, bytes4 s) internal pure returns (bool) {
        for (uint256 i = 0; i < a.length; i++) {
            if (a[i] == s) return true;
        }
        return false;
    }

    function _cutTrim(bytes4[] memory a, uint256 n) internal pure returns (bytes4[] memory out) {
        out = new bytes4[](n);
        for (uint256 i = 0; i < n; i++) {
            out[i] = a[i];
        }
    }
}
