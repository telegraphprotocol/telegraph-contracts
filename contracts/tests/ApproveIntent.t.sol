// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";
import "../evm/facets/AdminImportFacet.sol";
import "../evm/facets/MinerLifecycleFacet.sol";
import "../evm/facets/IntentCatalogFacet.sol";
import "../script/AdminImport.s.sol";

/// #574: signed intent registration (registerIntentApproved, Tier 5) and no
/// bond for anything imported while the migration is open.
contract ApproveIntentTest is FlywheelFixture {
    uint256 internal constant APPROVER_KEY = 1;
    address internal constant REGISTRANT = address(0xCAFE);
    address internal constant MINER = address(0x111);
    address internal constant AUTHOR = address(0xA07);
    string internal constant VECTOR = "tests/fixtures/approve_intent_vector.json";
    string internal constant INTENT = "PRICE_BTC";
    string internal constant DESC = "Spot price of Bitcoin in USD";
    uint64 internal constant PROPOSAL_USD = 2e6;

    uint256 internal admin0;
    IntentCatalogFacet internal catalog;
    MinerRegistryFacet internal miners;

    function setUp() public override {
        super.setUp();
        _cutMinerRegistry(false); // the migration stays open; tests close it
        _cutIntentRegistry();
        bytes4[] memory s = new bytes4[](6);
        s[0] = MinerRegistryFacet.setRegistrationApprover.selector;
        s[1] = MinerRegistryFacet.disableRegistrationApprovals.selector;
        s[2] = MinerRegistryFacet.registrationApprover.selector;
        s[3] = MinerRegistryFacet.minerCount.selector;
        s[4] = MinerRegistryFacet.isCanonicalIntent.selector;
        s[5] = MinerRegistryFacet.removeIntent.selector;
        bytes4[] memory l = new bytes4[](1);
        l[0] = MinerLifecycleFacet.reregisterMiner.selector;
        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](2);
        cuts[0] = IDiamondCut.FacetCut(address(new MinerRegistryFacet()), IDiamondCut.FacetCutAction.Add, s);
        cuts[1] = IDiamondCut.FacetCut(address(new MinerLifecycleFacet()), IDiamondCut.FacetCutAction.Add, l);
        IDiamondCut(diamond).diamondCut(cuts, address(0), "");
        IDiamondCut(diamond)
            .diamondCut(new AdminImport().addOnlyCut(diamond, address(new AdminImportFacet())), address(0), "");

        catalog = IntentCatalogFacet(diamond);
        miners = MinerRegistryFacet(diamond);
        miners.addPrefix("PRICE", 1);
        miners.setRegistrationApprover(vm.addr(APPROVER_KEY));
        catalog.setIntentProposalParams(PROPOSAL_USD, false);
        MinerRegistryFacet(diamond)
            .setMinerBondParams(LibMinerBond.Params(1e6, 1e5, 7e4, 9, 1 days));
        IntentRegistryFacet(diamond).setEntityBonds(5e6, 1e6);
        _fund(address(this));
        _fund(MINER);
        _fund(AUTHOR);
        _fund(REGISTRANT);
        admin0 = usdc.balanceOf(address(this));
    }

    function _fund(address who) internal {
        usdc.mint(who, 100e6);
        vm.prank(who);
        usdc.approve(diamond, type(uint256).max);
    }

    function _intents(uint256 n) internal pure returns (string[] memory a) {
        a = new string[](n);
        a[0] = "WEATHER_CHECK";
        if (n > 1) a[1] = "WEATHER_FORECAST";
    }

    function _miners(bytes32 h) internal pure returns (LibMigrationOps.MinerImport[] memory a) {
        a = new LibMigrationOps.MinerImport[](1);
        a[0] = LibMigrationOps.MinerImport(0, MINER, "https://example.com/m.yaml", h, MINER, 10_000, _intents(1));
    }

    function _update(uint256 id, bytes32 h) internal {
        vm.prank(MINER);
        miners.updateMiner(id, "https://example.com/m.yaml", h, MINER, 10_000, _intents(2));
    }

    function _assertNoBond(uint256 id) internal view {
        (uint256 usd, uint256 held) = miners.minerBond(id);
        assertEq(usd + held, 0, "bonded");
        assertEq(usdc.balanceOf(MINER), 100e6, "miner paid");
        assertEq(usdc.balanceOf(address(this)), admin0, "admin paid");
        assertEq(usdc.balanceOf(diamond), 0);
    }

    // ── imports ──────────────────────────────────────────────────────────────

    function test_importMiners_takesNoBond_andUpdatesStayFree() public {
        miners.importMiners(_miners(keccak256("m1")));
        _assertNoBond(1);
        miners.closeMigration(); // updates open when the migration closes
        _update(1, keccak256("m2"));
        _assertNoBond(1);
        _update(1, keccak256("m3"));
        _assertNoBond(1);
    }

    function test_importMinersAdmin_takesNoBondWhileOpen_andBondsAfter() public {
        AdminImportFacet(diamond).importMinersAdmin(_miners(keccak256("m1")));
        _assertNoBond(1);
        miners.closeMigration();
        _update(1, keccak256("m2"));
        _assertNoBond(1);
        AdminImportFacet(diamond).importMinersAdmin(_miners(keccak256("m3")));
        assertEq(usdc.balanceOf(address(this)), admin0 - 1e6, "after close the admin pays");
    }

    function test_afterClose_newRegistrationAndReregisterPay() public {
        miners.importMiners(_miners(keccak256("m1")));
        miners.closeMigration();

        // A new registration pays for its own intents only: the imported one is not counted.
        vm.prank(MINER);
        uint256 id = miners.registerMiner("https://example.com/n.yaml", keccak256("n"), MINER, 10_000, _intents(1));
        assertEq(usdc.balanceOf(MINER), 100e6 - 1e6);

        vm.prank(MINER);
        miners.deregisterMiner(1);
        (uint256 usd,) = miners.minerBond(id);
        assertEq(usd, 1e6, "ending the free one leaves the paid bond");
        vm.prank(MINER);
        MinerLifecycleFacet(diamond)
            .reregisterMiner(1, "https://example.com/m.yaml", keccak256("m2"), MINER, 10_000, _intents(1));
        assertEq(usdc.balanceOf(MINER), 100e6 - 1.1e6, "the reregistration pays");
        _update(1, keccak256("m3"));
        assertEq(usdc.balanceOf(MINER), 100e6 - 1.2e6, "and its updates pay");
    }

    function _wasm(bytes32 h) internal pure returns (AdminImportFacet.WasmImport[] memory a) {
        a = new AdminImportFacet.WasmImport[](1);
        a[0] = AdminImportFacet.WasmImport(AUTHOR, h, "ipfs://w", "PRICE", AUTHOR, "https://run.example/w");
    }

    function test_importWasms_takesNoBondWhileOpen_andBondsAfter() public {
        AdminImportFacet(diamond).importWasms(_wasm(keccak256("w1")));
        (,,,,,, uint256 bond,,) = IntentRegistryFacet(diamond).getWasm(1);
        assertEq(bond, 0);
        assertEq(usdc.balanceOf(address(this)), admin0);
        assertEq(usdc.balanceOf(diamond), 0);
        (uint64 adapterUsd,,,) = IntentRegistryFacet(diamond).entityBonds();
        assertEq(adapterUsd, 5e6, "the adapter bond is set back");
        vm.prank(AUTHOR);
        IntentRegistryFacet(diamond).deregisterEntity(1, 2);

        // Public registration bonds as before, even while the migration is open.
        vm.prank(AUTHOR);
        IntentRegistryFacet(diamond).registerWasm(keccak256("w2"), "ipfs://w", "PRICE", AUTHOR, "https://run.example/w");
        assertEq(usdc.balanceOf(AUTHOR), 95e6);

        miners.closeMigration();
        AdminImportFacet(diamond).importWasms(_wasm(keccak256("w3")));
        assertEq(usdc.balanceOf(address(this)), admin0 - 5e6, "after close the admin pays");
    }

    // ── signed intent registration ───────────────────────────────────────────

    function _spec() internal pure returns (LibIntentCatalog.Spec memory s) {
        string[] memory keys = new string[](2);
        (keys[0], keys[1]) = ("BTC", "USD");
        s = LibIntentCatalog.Spec({
            comparatorCode: 1,
            toleranceBps: 50,
            scale: 100,
            questionKeys: keys,
            questionTemplate: "price of {key}",
            label: "price",
            fusion: "",
            responseFormat: '{"type":"number"}',
            truthParams: "{}"
        });
    }

    function _structHash(address who, string memory intent, uint256 deadline) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(
                keccak256("ApproveIntent(address registrant,bytes32 payloadHash,uint256 deadline)"),
                who,
                keccak256(abi.encode(intent, DESC, _spec())),
                deadline
            )
        );
    }

    function _digest(address verifying, bytes32 structHash) internal view returns (bytes32) {
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("Telegraph"),
                keccak256("1"),
                block.chainid,
                verifying
            )
        );
        return keccak256(abi.encodePacked("\x19\x01", domain, structHash));
    }

    function _sign(uint256 key, address verifying, bytes32 structHash) internal view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, _digest(verifying, structHash));
        return abi.encodePacked(r, s, v);
    }

    function _approval(uint256 deadline) internal view returns (bytes memory) {
        return _sign(APPROVER_KEY, diamond, _structHash(REGISTRANT, INTENT, deadline));
    }

    function _register(uint256 deadline, bytes memory approval) internal {
        vm.prank(REGISTRANT);
        catalog.registerIntentApproved(INTENT, DESC, _spec(), deadline, approval);
    }

    function _expect(string memory why, address who, string memory intent, string memory desc,
        LibIntentCatalog.Spec memory spec, uint256 deadline, bytes memory approval) internal {
        vm.prank(who);
        vm.expectRevert(bytes(why));
        catalog.registerIntentApproved(intent, desc, spec, deadline, approval);
    }

    function test_approvedIntent_isAddedAsApproveIntentAddsIt() public {
        uint256 deadline = vm.getBlockTimestamp() + 1 hours;
        vm.expectEmit(diamond);
        emit IntentCatalogFacet.IntentAdded(INTENT, DESC, REGISTRANT);
        vm.expectEmit(diamond);
        emit IntentCatalogFacet.IntentSpecSet(INTENT, _spec());
        _register(deadline, _approval(deadline));
        assertTrue(miners.isCanonicalIntent(INTENT));
        assertEq(catalog.getIntentSpec(INTENT).toleranceBps, 50);
        assertEq(catalog.getIntentVersion(INTENT), 1);
        (address creator,) = catalog.getIntentCreator(INTENT);
        assertEq(creator, address(0), "no creator: it cannot be retired");
    }

    function test_approval_isBoundToEveryFieldAndUsedOnce() public {
        uint256 d = vm.getBlockTimestamp() + 1 hours;
        bytes memory a = _approval(d);
        LibIntentCatalog.Spec memory spec = _spec();
        _expect("not approved", address(0xBAD), INTENT, DESC, spec, d, a);
        _expect("not approved", REGISTRANT, "PRICE_ETH", DESC, spec, d, a);
        _expect("not approved", REGISTRANT, INTENT, "other", spec, d, a);
        _expect("not approved", REGISTRANT, INTENT, DESC, spec, d + 1, a);
        spec.toleranceBps = 51;
        _expect("not approved", REGISTRANT, INTENT, DESC, spec, d, a);
        _expect("not approved", REGISTRANT, INTENT, DESC, _spec(), d,
            _sign(2, diamond, _structHash(REGISTRANT, INTENT, d)));
        _register(d, a);
        _expect("approval already used", REGISTRANT, INTENT, DESC, _spec(), d, a);
    }

    function test_approval_expires_andNeedsAnApprover() public {
        uint256 d = vm.getBlockTimestamp() + 1 hours;
        bytes memory a = _approval(d);
        miners.disableRegistrationApprovals();
        assertEq(miners.registrationApprover(), address(0));
        _expect("approvals off", REGISTRANT, INTENT, DESC, _spec(), d, a);
        miners.setRegistrationApprover(vm.addr(APPROVER_KEY));
        vm.warp(d + 1);
        _expect("approval expired", REGISTRANT, INTENT, DESC, _spec(), d, a);
    }

    function test_disableRegistrationApprovals_ownerOnly() public {
        vm.prank(REGISTRANT);
        vm.expectRevert("not the owner");
        miners.disableRegistrationApprovals();
        assertEq(miners.registrationApprover(), vm.addr(APPROVER_KEY));
    }

    function test_approvedIntent_refusesExistingAndRemoved() public {
        uint256 d = vm.getBlockTimestamp() + 1 hours;
        bytes memory a = _approval(d);
        catalog.addIntent(INTENT, DESC, _spec());
        _expect("IntentCatalog: intent exists", REGISTRANT, INTENT, DESC, _spec(), d, a);
        miners.removeIntent(INTENT);
        _expect("IntentCatalog: removed by governance", REGISTRANT, INTENT, DESC, _spec(), d, a);
    }

    /// A proposal cannot block a signed name: it is rejected, and its bond goes
    /// back even when rejectIntent would keep it.
    function test_approvedIntent_takesAPendingProposal() public {
        catalog.setIntentProposalParams(PROPOSAL_USD, true);
        vm.prank(AUTHOR);
        catalog.proposeIntent(INTENT, "a squatter's text", _spec());
        uint256 d = vm.getBlockTimestamp() + 1 hours;
        uint64 unlockAt = uint64(vm.getBlockTimestamp() + 1 days);
        bytes memory a = _approval(d);
        vm.expectEmit(diamond);
        emit IntentCatalogFacet.MinerBondReleased(AUTHOR, PROPOSAL_USD, unlockAt);
        vm.expectEmit(diamond);
        emit IntentCatalogFacet.IntentProposalResolved(INTENT, AUTHOR, 2, PROPOSAL_USD);
        _register(d, a);
        assertTrue(miners.isCanonicalIntent(INTENT));
        assertEq(catalog.getIntentDescriptionAt(INTENT, 1), DESC, "the signed text, not the proposed one");
        assertEq(catalog.getIntentProposal(INTENT).proposer, address(0));
        vm.warp(unlockAt);
        vm.prank(AUTHOR);
        miners.withdrawMinerBond();
        assertEq(usdc.balanceOf(AUTHOR), 100e6);
    }

    function test_approvedIntent_refusesADuplicateSpec() public {
        uint256 d = vm.getBlockTimestamp() + 1 hours;
        _register(d, _approval(d));
        _expect("IntentCatalog: duplicate spec", REGISTRANT, "PRICE_XBT", DESC, _spec(), d,
            _sign(APPROVER_KEY, diamond, _structHash(REGISTRANT, "PRICE_XBT", d)));
    }

    function test_approvedIntent_runsCheckIntent() public {
        uint256 d = vm.getBlockTimestamp() + 1 hours;
        _expect("IntentCatalog: name is not A-Z 0-9 _", REGISTRANT, "PRICE_btc", DESC, _spec(), d,
            _sign(APPROVER_KEY, diamond, _structHash(REGISTRANT, "PRICE_btc", d)));
    }

    function test_approvedIntent_noBondWhileMigrationOpen() public {
        uint256 d = vm.getBlockTimestamp() + 1 hours;
        _register(d, _approval(d));
        assertEq(usdc.balanceOf(REGISTRANT), 100e6);
        assertEq(usdc.balanceOf(diamond), 0);
    }

    function test_approvedIntent_afterMigration_postsBondAndReleasesItOnTheDelay() public {
        miners.closeMigration();
        uint256 d = vm.getBlockTimestamp() + 1 hours;
        uint64 unlockAt = uint64(vm.getBlockTimestamp() + 1 days);
        vm.expectEmit(diamond);
        emit IntentCatalogFacet.MinerBondReleased(REGISTRANT, PROPOSAL_USD, unlockAt);
        _register(d, _approval(d));
        assertEq(usdc.balanceOf(REGISTRANT), 100e6 - PROPOSAL_USD);
        assertEq(usdc.balanceOf(diamond), PROPOSAL_USD);
        vm.startPrank(REGISTRANT);
        vm.expectRevert("bond still locked");
        miners.withdrawMinerBond();
        vm.warp(unlockAt);
        miners.withdrawMinerBond();
        vm.stopPrank();
        assertEq(usdc.balanceOf(REGISTRANT), 100e6);
    }

    // ── the vector the node's signer must reproduce ──────────────────────────

    /// The committed inputs, payload hash, digest and signature (anvil key 0,
    /// chain 31337), accepted by a diamond at the vector's address.
    function test_goVector() public {
        string memory j = vm.readFile(VECTOR);
        uint256 key = vm.parseJsonUint(j, ".privateKey");
        address at = vm.parseJsonAddress(j, ".verifyingContract");
        address who = vm.parseJsonAddress(j, ".registrant");
        string memory intent = vm.parseJsonString(j, ".intent");
        string memory desc = vm.parseJsonString(j, ".description");
        uint256 deadline = vm.parseJsonUint(j, ".deadline");
        LibIntentCatalog.Spec memory spec;
        spec.truthParams = "{}";

        assertEq(block.chainid, vm.parseJsonUint(j, ".chainId"));
        assertEq(vm.addr(key), vm.parseJsonAddress(j, ".approver"));
        bytes32 payload = keccak256(abi.encode(intent, desc, spec));
        assertEq(vm.parseJsonBytes32(j, ".payloadHash"), payload, "payloadHash");
        bytes32 h = keccak256(
            abi.encode(
                keccak256("ApproveIntent(address registrant,bytes32 payloadHash,uint256 deadline)"), who, payload, deadline
            )
        );
        assertEq(vm.parseJsonBytes32(j, ".digest"), _digest(at, h), "digest");
        bytes memory sig = vm.parseJsonBytes(j, ".signature");
        assertEq(sig, _sign(key, at, h), "signature");

        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](2);
        bytes4[] memory a = new bytes4[](3);
        a[0] = MinerRegistryFacet.setRegistrationApprover.selector;
        a[1] = MinerRegistryFacet.addPrefix.selector;
        a[2] = MinerRegistryFacet.isCanonicalIntent.selector;
        cuts[0] = IDiamondCut.FacetCut(address(new MinerRegistryFacet()), IDiamondCut.FacetCutAction.Add, a);
        cuts[1] = IDiamondCut.FacetCut(
            address(new IntentCatalogFacet()), IDiamondCut.FacetCutAction.Add, FacetSelectors.getIntentCatalogSelectors()
        );
        deployCodeTo("Diamond.sol:Diamond", abi.encode(cuts, Diamond.DiamondArgs(address(this))), at);
        MinerRegistryFacet(at).addPrefix("TEST_APPROVAL", 3);
        MinerRegistryFacet(at).setRegistrationApprover(vm.addr(key));
        vm.prank(who);
        IntentCatalogFacet(at).registerIntentApproved(intent, desc, spec, deadline, sig);
        assertTrue(MinerRegistryFacet(at).isCanonicalIntent(intent));
    }
}
