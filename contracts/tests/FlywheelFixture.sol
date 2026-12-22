// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "./DiamondTestHelper.sol";
import "../evm/facets/core/Diamond.sol";
import "../evm/facets/AdminFacet.sol";
import "../evm/facets/TreasuryFacet.sol";
import "../evm/facets/ViewFacet.sol";
import "../evm/facets/LedgerFacet.sol";
import "../evm/libraries/LibLedgerProof.sol";
import "./LedgerHeaders.sol";
import "../evm/facets/SettlementFacet.sol";
import "../evm/facets/ValidatorRegistryFacet.sol";
import "../evm/facets/EntitlementFacet.sol";
import "../evm/facets/JobFacet.sol";
import "../evm/facets/MinerRegistryFacet.sol";
import "../evm/facets/IntentRegistryFacet.sol";
import "../evm/libraries/LibEntitlement.sol";
import "../evm/libraries/LibRevenue.sol";
import "../evm/test/SimpleERC20.sol";
import "../evm/interfaces/diamond/IDiamondCut.sol";
import "../script/FacetSelectors.sol";

/// Shared setup for the suites that need a real diamond with real USDC: paid
/// epochs settle, their USDC is split 40/40/20, the roots commit it, claims pay it.
/// Test-only: writes a miner registration the way MinerRegistryFacet would,
/// without the YAML and intent plumbing these suites do not exercise.
contract MinerSeedFacet {
    function seedMiner(uint256 id, address registrant, address feeAddress) external {
        DiamondStorage.MinerRecord storage m = DiamondStorage.getStorage().minerRecords[id];
        m.miner = registrant;
        m.feeAddress = feeAddress;
        m.active = true;
    }

    /// Puts an intent in the canonical set, which createJob requires.
    function seedIntent(string calldata intent) external {
        DiamondStorage.getStorage().isCanonicalIntentSet[keccak256(bytes(intent))] = true;
    }
}

abstract contract FlywheelFixture is Test {
    uint256 internal constant USDC = 1e6;

    DiamondTestHelper internal helper;
    address internal diamond;
    SimpleERC20 internal usdc;

    address internal owner = address(this);
    address payable internal treasury = payable(address(0x7EA5));
    address internal keeper = address(0x4EE9);
    address internal agent = address(0xA6E7);
    address internal payoutA = address(0xA11CE);
    address internal payoutB = address(0xB0B);
    address internal validator = address(0x7A1);
    address internal evaluator = address(0xE7A1);
    address internal registrantA = address(0xA0);
    address internal registrantB = address(0xB0);
    uint256 internal constant REG_A = 11;
    uint256 internal constant REG_B = 12;

    function setUp() public virtual {
        vm.warp(1_700_000_000);
        helper = new DiamondTestHelper();
        diamond = address(helper.deployDiamond(owner));
        helper.initializeDiamond(diamond, owner);
        _cutFacets();

        usdc = new SimpleERC20("USD Coin", "USDC", 6);

        LedgerFacet(diamond).setUSDCToken(address(usdc));
        TreasuryFacet(diamond).setTreasury(treasury);
        SettlementFacet(diamond).setSettlementOracle(keeper);
        ValidatorRegistryFacet(diamond).setBLSBypass(true, true);
        // Miners A and B as registered: their fee addresses are the payouts.
        MinerSeedFacet(diamond).seedMiner(REG_A, registrantA, payoutA);
        MinerSeedFacet(diamond).seedMiner(REG_B, registrantB, payoutB);
        // The intents these suites' jobs ask for.
        MinerSeedFacet(diamond).seedIntent("WEATHER_CHECK");
        MinerSeedFacet(diamond).seedIntent("WEATHER_FORECAST");
        // Ledger mechanics suites run with every root attested; RootAttest.t.sol tests the attestation rule.
        vm.store(diamond, LibRootAttest.POSITION, bytes32(uint256(type(uint64).max)));
    }

    // ── Setup helpers ────────────────────────────────────────────────────────

    // Protocol fees are owed to the Treasury and claimed (audit #6).
    function _claimFees() internal {
        if (TreasuryFacet(diamond).protocolFeesOwed() > 0) TreasuryFacet(diamond).claimProtocolFees();
    }

    function _cutFacets() internal {
        bytes4[] memory adminSel = new bytes4[](1);
        adminSel[0] = AdminFacet.setMachina.selector;
        bytes4[] memory treasurySel = new bytes4[](7);
        treasurySel[0] = TreasuryFacet.setTreasury.selector;
        treasurySel[1] = TreasuryFacet.getTreasury.selector;
        treasurySel[2] = TreasuryFacet.rescueERC20.selector;
        treasurySel[3] = TreasuryFacet.rescuableBalance.selector;
        treasurySel[4] = TreasuryFacet.claimProtocolFees.selector;
        treasurySel[5] = TreasuryFacet.protocolFeesOwed.selector;
        treasurySel[6] = TreasuryFacet.obligations.selector;
        bytes4[] memory viewSel = new bytes4[](1);
        viewSel[0] = ViewFacet.machinaToken.selector;

        bytes4[] memory seedSel = new bytes4[](2);
        seedSel[0] = MinerSeedFacet.seedMiner.selector;
        seedSel[1] = MinerSeedFacet.seedIntent.selector;

        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](10);
        cuts[0] = IDiamondCut.FacetCut(address(new AdminFacet()), IDiamondCut.FacetCutAction.Add, adminSel);
        cuts[1] = IDiamondCut.FacetCut(address(new TreasuryFacet()), IDiamondCut.FacetCutAction.Add, treasurySel);
        cuts[2] = IDiamondCut.FacetCut(address(new ViewFacet()), IDiamondCut.FacetCutAction.Add, viewSel);
        cuts[3] = IDiamondCut.FacetCut(
            address(new LedgerFacet()), IDiamondCut.FacetCutAction.Add, FacetSelectors.getLedgerSelectors()
        );
        cuts[4] = IDiamondCut.FacetCut(
            address(new SettlementFacet()), IDiamondCut.FacetCutAction.Add, FacetSelectors.getSettlementSelectors()
        );
        cuts[5] = IDiamondCut.FacetCut(
            address(new ValidatorRegistryFacet()),
            IDiamondCut.FacetCutAction.Add,
            FacetSelectors.getValidatorRegistrySelectors()
        );
        cuts[6] = IDiamondCut.FacetCut(
            address(new EntitlementFacet()), IDiamondCut.FacetCutAction.Add, FacetSelectors.getEntitlementSelectors()
        );
        cuts[7] = IDiamondCut.FacetCut(
            address(new JobFacet()), IDiamondCut.FacetCutAction.Add, FacetSelectors.getJobSelectors()
        );
        cuts[8] = IDiamondCut.FacetCut(address(new MinerSeedFacet()), IDiamondCut.FacetCutAction.Add, seedSel);
        cuts[9] = IDiamondCut.FacetCut(
            address(new RevenueFacet()), IDiamondCut.FacetCutAction.Add, FacetSelectors.getRevenueSelectors()
        );
        IDiamondCut(diamond).diamondCut(cuts, address(0), "");
    }

    /// Registration and the miner bond (MinerRegistryFacet), for the suites
    /// that register through it rather than seedMiner. Closes the migration:
    /// registration waits for it (audit D-R01).
    function _cutMinerRegistry() internal {
        _cutMinerRegistry(true);
    }

    function _cutMinerRegistry(bool closeMigration) internal {
        bytes4[] memory sel = new bytes4[](17);
        // The intent catalog: prefixes (LibIntentCatalog). Bonded proposals
        // are IntentCatalogFacet's, cut below.
        sel[16] = MinerRegistryFacet.addPrefix.selector;
        sel[0] = MinerRegistryFacet.registerMiner.selector;
        sel[1] = MinerRegistryFacet.deregisterMiner.selector;
        sel[2] = MinerRegistryFacet.updateMiner.selector;
        sel[3] = MinerRegistryFacet.getMiner.selector;
        sel[4] = MinerRegistryFacet.setMinerBondParams.selector;
        sel[5] = MinerRegistryFacet.minerBondParams.selector;
        sel[6] = MinerRegistryFacet.quoteMinerBond.selector;
        sel[7] = MinerRegistryFacet.minerBond.selector;
        sel[8] = MinerRegistryFacet.releasedMinerBond.selector;
        sel[9] = MinerRegistryFacet.withdrawMinerBond.selector;
        sel[10] = MinerRegistryFacet.minerBondOf.selector;
        sel[11] = MinerRegistryFacet.importMiners.selector;
        sel[12] = MinerRegistryFacet.updateMinerFor.selector;
        sel[13] = MinerRegistryFacet.registerMinerFor.selector;
        sel[14] = MinerRegistryFacet.closeMigration.selector;
        sel[15] = MinerRegistryFacet.migrationOpen.selector;
        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](2);
        cuts[0] = IDiamondCut.FacetCut(address(new MinerRegistryFacet()), IDiamondCut.FacetCutAction.Add, sel);
        cuts[1] = IDiamondCut.FacetCut(
            address(new IntentCatalogFacet()),
            IDiamondCut.FacetCutAction.Add,
            FacetSelectors.getIntentCatalogSelectors()
        );
        IDiamondCut(diamond).diamondCut(cuts, address(0), "");
        if (closeMigration) MinerRegistryFacet(diamond).closeMigration();
    }

    /// Opens miner registration by closing the migration, if still open.
    function _openRegistration() internal {
        if (MinerRegistryFacet(diamond).migrationOpen()) MinerRegistryFacet(diamond).closeMigration();
    }

    /// WASM registration and the adapter / contributor bonds (IntentRegistryFacet).
    function _cutIntentRegistry() internal {
        bytes4[] memory sel = new bytes4[](8);
        sel[0] = IntentRegistryFacet.registerWasm.selector;
        sel[1] = IntentRegistryFacet.deregisterEntity.selector;
        sel[2] = IntentRegistryFacet.getWasm.selector;
        sel[3] = IntentRegistryFacet.bondContributor.selector;
        sel[4] = IntentRegistryFacet.unbondContributor.selector;
        sel[5] = IntentRegistryFacet.contributorBond.selector;
        sel[6] = IntentRegistryFacet.setEntityBonds.selector;
        sel[7] = IntentRegistryFacet.entityBonds.selector;
        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](1);
        cuts[0] = IDiamondCut.FacetCut(address(new IntentRegistryFacet()), IDiamondCut.FacetCutAction.Add, sel);
        IDiamondCut(diamond).diamondCut(cuts, address(0), "");
    }

    /// The genesis bond: $1, $0.10 through the ninth intent, $0.07 after.
    function _setGenesisBond() internal {
        MinerRegistryFacet(diamond)
            .setMinerBondParams(
                LibMinerBond.Params({
                baseUsd: 1_000_000, additionalUsd: 100_000, bulkUsd: 70_000, fullPriceIntents: 9, releaseDelay: 0
            })
            );
    }

    function _deposit(uint256 amount) internal {
        usdc.mint(agent, amount);
        vm.startPrank(agent);
        usdc.approve(diamond, amount);
        LedgerFacet(diamond).depositUSDC(amount);
        vm.stopPrank();
    }

    /// Jobs are paid from the wallet: mints `amount` to `agent` and approves it.
    function _fundWallet(uint256 amount) internal {
        usdc.mint(agent, amount);
        vm.prank(agent);
        usdc.approve(diamond, amount);
    }

    /// `agent`'s ledger deposits (job refunds land here too).
    function _deposited(address a) internal view returns (uint256 d) {
        (d,,,) = LedgerFacet(diamond).ledgerAccount(a);
    }

    /// What _settle has charged `agent` so far (its cumulative leaf).
    uint64 internal agentCharged;

    /// Settles `epochId` with a root that charges `agent` `gross` more. At
    /// activation delay 0 (test chains) the root activates in the same call,
    /// so the charge is split at once, as a deduction was.
    function _settle(uint256 epochId, bytes32 psr, uint256 gross) internal {
        agentCharged += uint64(gross);
        LibLedger.Header memory h =
            agentCharged == 0 ? _emptyHeader() : _oneLeafHeader(agent, agentCharged, 0);
        vm.prank(keeper);
        SettlementFacet(diamond).submitEpoch(epochId, psr, hex"", 0, gross, h);
    }

    function _emptyHeader() internal view returns (LibLedger.Header memory) {
        return LedgerHeaders.empty();
    }

    /// A root whose only leaf is (a, charged, credited), cut off now.
    function _oneLeafHeader(address a, uint64 charged, uint64 credited)
        internal
        view
        returns (LibLedger.Header memory)
    {
        return LedgerHeaders.oneLeaf(a, charged, credited);
    }

    function _emptyRoots() internal pure returns (LibEntitlement.Roots memory r) {}

    function _pair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }

    function _one(bytes32 sibling) internal pure returns (bytes32[] memory p) {
        p = new bytes32[](1);
        p[0] = sibling;
    }

    function _setDelay(uint64 d) internal {
        EntitlementFacet(diamond).setEntitlementActivationDelay(d);
    }

    /// Gas a refunded duty is short by design: LibGasRefund pays calldata at 4
    /// a byte, not 16, and its fixed overhead leaves out ~2,700 of dispatch,
    /// pool write, transfer and event; plus 2,500 because the node key is cold
    /// in a test (warm on chain, as tx.origin).
    uint256 internal constant REFUND_SHORTFALL = 5_500;

    /// What the node key really pays for the last call at `price`, with
    /// vm.startStateDiffRecording() started just before it. Forge charges a
    /// call from a test like a transaction (lastCallGas includes 21,000 and
    /// calldata), so only the EVM's storage refund (EIP-2200/3529, at most a
    /// fifth) comes off. It comes from the state diff, with each slot's value
    /// when recording started as its original: forge's own figure treats the
    /// whole test as one transaction.
    function _netCost(uint256 price) internal returns (uint256) {
        uint256 gross = vm.lastCallGas().gasTotalUsed;
        uint256 back = _evmRefund(vm.stopAndReturnStateDiff());
        return (gross - (back < gross / 5 ? back : gross / 5)) * price;
    }

    /// The least a refund for `data` at `price` may be: `cost` less what the
    /// refund leaves out on purpose (REFUND_SHORTFALL, and 12 a non-zero byte).
    function _refundFloor(uint256 cost, bytes memory data, uint256 price) internal pure returns (uint256) {
        uint256 gap = REFUND_SHORTFALL;
        for (uint256 i; i < data.length; i++) {
            if (data[i] != 0) gap += 12;
        }
        return cost - gap * price;
    }

    function _evmRefund(Vm.AccountAccess[] memory acc) internal pure returns (uint256 back) {
        uint256 n;
        for (uint256 i; i < acc.length; i++) {
            n += acc[i].storageAccesses.length;
        }
        bytes32[] memory keys = new bytes32[](n);
        bytes32[] memory original = new bytes32[](n);
        uint256 k;
        int256 r;
        for (uint256 i; i < acc.length; i++) {
            for (uint256 j; j < acc[i].storageAccesses.length; j++) {
                Vm.StorageAccess memory s = acc[i].storageAccesses[j];
                if (s.reverted) continue;
                bytes32 key = keccak256(abi.encode(s.account, s.slot));
                uint256 m;
                while (m < k && keys[m] != key) m++;
                if (m == k) (keys[k], original[k++]) = (key, s.previousValue);
                if (!s.isWrite || s.previousValue == s.newValue) continue;
                (bytes32 o, bytes32 c, bytes32 v) = (original[m], s.previousValue, s.newValue);
                if (o == c) {
                    if (o != 0 && v == 0) r += 4_800;
                    continue;
                }
                if (o != 0) {
                    if (c == 0) r -= 4_800;
                    else if (v == 0) r += 4_800;
                }
                if (o == v) r += o == 0 ? int256(19_900) : int256(2_800);
            }
        }
        back = r > 0 ? uint256(r) : 0;
    }
}
