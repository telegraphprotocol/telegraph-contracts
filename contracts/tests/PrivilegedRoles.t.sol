// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";
import "../script/DeployProd.s.sol";

/// A DeployProd diamond, plus the PricingFacet DeployProd cuts in run().
contract ProdDiamondBuilder is DeployProd {
    function build(address owner_) external returns (address) {
        bytes memory init = abi.encodeWithSelector(
            AdminFacet.initializeDiamond.selector, "Ethereum", 1, "Telegraph", "MSG", address(0), 0
        );
        return _deployDiamond(_deployFacetsAndBuildCuts(), owner_, init);
    }

    function pricingCut() external returns (IDiamondCut.FacetCut[] memory c) {
        c = new IDiamondCut.FacetCut[](1);
        c[0] = _toCut(address(new PricingFacet()), getPricingSelectors());
    }
}

/// Every owner function DeployProd routes, shared with AccessManagerTiers.t.sol.
abstract contract OwnerCallList is Test {
    address internal stranger = address(0x5713A9);
    address internal diamond;

    struct Call {
        string name;
        bytes data;
    }

    /// A DeployProd diamond owned by `owner_`, with PricingFacet.
    function _buildProd(address owner_) internal returns (address d) {
        ProdDiamondBuilder b = new ProdDiamondBuilder();
        d = b.build(owner_);
        IDiamondCut.FacetCut[] memory c = b.pricingCut();
        vm.prank(owner_);
        IDiamondCut(d).diamondCut(c, address(0), "");
    }

    /// Every owner-gated function DeployProd routes (patterns A and C, plus
    /// the transfer). setGasUsdcRate and the legacy facets are not routed.
    function _ownerCalls() internal view returns (Call[] memory c) {
        IDiamondCut.FacetCut[] memory noCut;
        LibIntentCatalog.Spec memory spec;
        LibMinerBond.Params memory bond;
        LibMigrationOps.MinerImport[] memory imports;
        string[] memory names = new string[](0);
        uint8[] memory kinds = new uint8[](0);
        uint256[4] memory tiers;
        c = new Call[](62);
        uint256 i;
        c[i++] = Call("setEntryFees", abi.encodeCall(AdminFacet.setEntryFees, (new address[](0), new uint256[](0))));
        c[i++] = Call("setStartChain", abi.encodeCall(AdminFacet.setStartChain, ("x")));
        c[i++] = Call("setChainType", abi.encodeCall(AdminFacet.setChainType, ("x", true)));
        c[i++] = Call("setDistributionContract", abi.encodeCall(AdminFacet.setDistributionContract, (stranger)));
        c[i++] = Call("setPriceMapping", abi.encodeCall(AdminFacet.setPriceMapping, ("x", "y", 1)));
        c[i++] = Call("diamondCut", abi.encodeCall(IDiamondCut.diamondCut, (noCut, address(0), "")));
        c[i++] = Call("setMachina", abi.encodeCall(AdminFacet.setMachina, (stranger)));
        c[i++] = Call("setProtocolParams", abi.encodeCall(AdminFacet.setProtocolParams, (LibParams.defaults())));
        c[i++] = Call("setParamBounds", abi.encodeCall(AdminFacet.setParamBounds, (100_000, 1, 1, 0)));
        c[i++] = Call("transferOwnership", abi.encodeCall(AdminFacet.transferOwnership, (stranger)));
        c[i++] = Call("vetoEntitlementRoots", abi.encodeCall(EntitlementFacet.vetoEntitlementRoots, (1)));
        c[i++] = Call("vetoEntitlementRootsThrough", abi.encodeCall(EntitlementFacet.vetoEntitlementRootsThrough, (1)));
        c[i++] = Call(
            "setEntitlementActivationDelay", abi.encodeCall(EntitlementFacet.setEntitlementActivationDelay, (1 days))
        );
        c[i++] = Call("setUSDCToken", abi.encodeCall(LedgerFacet.setUSDCToken, (stranger)));
        c[i++] = Call("setDefaultChargeLimit", abi.encodeCall(LedgerFacet.setDefaultChargeLimit, (1)));
        c[i++] = Call("setLedgerChargeCap", abi.encodeCall(LedgerFacet.setLedgerChargeCap, (1)));
        c[i++] = Call("setLedgerGuardian", abi.encodeCall(LedgerFacet.setLedgerGuardian, (stranger)));
        c[i++] = Call("addIntent", abi.encodeCall(IntentCatalogFacet.addIntent, ("FX_NOW_X", "d", spec)));
        c[i++] = Call(
            "addIntents",
            abi.encodeCall(IntentCatalogFacet.addIntents, (names, new string[](0), new LibIntentCatalog.Spec[](0)))
        );
        c[i++] = Call("indexIntents", abi.encodeCall(IntentCatalogFacet.indexIntents, (names)));
        c[i++] = Call("suspendIntent", abi.encodeCall(IntentCatalogFacet.suspendIntent, ("FX_NOW_X")));
        c[i++] = Call("resumeIntent", abi.encodeCall(IntentCatalogFacet.resumeIntent, ("FX_NOW_X")));
        c[i++] = Call(
            "approveBootstrapEvaluator", abi.encodeCall(IntentCatalogFacet.approveBootstrapEvaluator, ("FX_NOW_X"))
        );
        c[i++] =
            Call("revokeBootstrapEvaluator", abi.encodeCall(IntentCatalogFacet.revokeBootstrapEvaluator, ("FX_NOW_X")));
        c[i++] = Call("setRegisterIntentUsd", abi.encodeCall(IntentCatalogFacet.setRegisterIntentUsd, (1)));
        c[i++] = Call("approveIntent", abi.encodeCall(IntentCatalogFacet.approveIntent, ("FX_NOW_X", "d", spec)));
        c[i++] = Call("rejectIntent", abi.encodeCall(IntentCatalogFacet.rejectIntent, ("FX_NOW_X")));
        c[i++] =
            Call("setIntentProposalParams", abi.encodeCall(IntentCatalogFacet.setIntentProposalParams, (1, false)));
        c[i++] = Call(
            "registerCollector", abi.encodeCall(IntentRegistryFacet.registerCollector, ("u", bytes32(uint256(1)), stranger))
        );
        c[i++] = Call(
            "registerBackupWasm", abi.encodeCall(IntentRegistryFacet.registerBackupWasm, (bytes32(uint256(1)), "u"))
        );
        c[i++] = Call("setEntityBonds", abi.encodeCall(IntentRegistryFacet.setEntityBonds, (1, 1)));
        c[i++] = Call("setJobBasePrice", abi.encodeCall(JobFacet.setJobBasePrice, (1)));
        c[i++] = Call("importMiners", abi.encodeCall(MinerRegistryFacet.importMiners, (imports)));
        c[i++] = Call("closeMigration", abi.encodeCall(MinerRegistryFacet.closeMigration, ()));
        c[i++] = Call("setMinerBondParams", abi.encodeCall(MinerRegistryFacet.setMinerBondParams, (bond)));
        c[i++] = Call("addPrefix", abi.encodeCall(MinerRegistryFacet.addPrefix, ("NEWFAM", 1)));
        c[i++] = Call("addPrefixes", abi.encodeCall(MinerRegistryFacet.addPrefixes, (names, kinds)));
        c[i++] = Call("removePrefix", abi.encodeCall(MinerRegistryFacet.removePrefix, ("FX")));
        c[i++] = Call("setIntentKinds", abi.encodeCall(MinerRegistryFacet.setIntentKinds, (names, kinds)));
        c[i++] = Call("removeIntent", abi.encodeCall(MinerRegistryFacet.removeIntent, ("FX_NOW_X")));
        c[i++] = Call("disableRegistrationApprovals", abi.encodeCall(MinerRegistryFacet.disableRegistrationApprovals, ()));
        c[i++] = Call("setRegistrationApprover", abi.encodeCall(MinerRegistryFacet.setRegistrationApprover, (stranger)));
        c[i++] = Call("setDemandTiers", abi.encodeCall(PricingFacet.setDemandTiers, (tiers, tiers)));
        c[i++] = Call("setVolumeOracle", abi.encodeCall(PricingFacet.setVolumeOracle, (stranger)));
        c[i++] = Call("setMinBlockSpacing", abi.encodeCall(SettlementFacet.setMinBlockSpacing, (1)));
        c[i++] = Call("setSettlementOracle", abi.encodeCall(SettlementFacet.setSettlementOracle, (stranger)));
        c[i++] = Call("pause", abi.encodeCall(SettlementFacet.pause, ()));
        c[i++] = Call("unpause", abi.encodeCall(SettlementFacet.unpause, ()));
        c[i++] = Call("approveRootsThrough", abi.encodeCall(EntitlementFacet.approveRootsThrough, (1)));
        c[i++] = Call("setTreasury", abi.encodeCall(TreasuryFacet.setTreasury, (payable(stranger))));
        c[i++] = Call("rescueERC20", abi.encodeCall(TreasuryFacet.rescueERC20, (stranger, stranger, 1)));
        c[i++] = Call("emergencyWithdraw", abi.encodeCall(TreasuryFacet.emergencyWithdraw, (stranger, stranger, 1)));
        c[i++] =
            Call("emergencyWithdrawNative", abi.encodeCall(TreasuryFacet.emergencyWithdrawNative, (payable(stranger), 1)));
        c[i++] = Call("setBLSBypass", abi.encodeCall(ValidatorRegistryFacet.setBLSBypass, (true, true)));
        c[i++] = Call(
            "setValidatorRegistrationOpen", abi.encodeCall(ValidatorRegistryFacet.setValidatorRegistrationOpen, (true))
        );
        c[i++] = Call("approveValidatorSeat", abi.encodeCall(ValidatorRegistryFacet.approveValidatorSeat, (stranger, true)));
        c[i++] = Call("recomputeActiveSet", abi.encodeCall(ValidatorRegistryFacet.recomputeActiveSet, ()));
        c[i++] = Call("setGasRefundMaxPrice", abi.encodeCall(WalletFacet.setGasRefundMaxPrice, (1)));
        c[i++] = Call("setGasRefundOverhead", abi.encodeCall(WalletFacet.setGasRefundOverhead, (20_000)));
        c[i++] = Call("reimburseFromSubsidy", abi.encodeCall(WalletFacet.reimburseFromSubsidy, (payable(stranger), 0)));
        c[i++] = Call("blacklistWallet", abi.encodeCall(WebSocketFacet.blacklistWallet, (stranger)));
        c[i++] = Call("unblacklistWallet", abi.encodeCall(WebSocketFacet.unblacklistWallet, (stranger)));
        assert(i == c.length);
    }
}

/// MN-133: every owner function DeployProd routes refuses everyone but the
/// owner with exactly "not the owner" (an argument check that ran first would
/// hide a missing gate), the pending owner included, and the old owner after a
/// handover.
contract PrivilegedRolesTest is OwnerCallList {
    address internal owner = address(0x0A11CE);
    address internal next = address(0x5AFE);

    function setUp() public {
        diamond = _buildProd(owner);
    }

    function _notTheOwner() internal pure returns (bytes memory) {
        return abi.encodeWithSignature("Error(string)", "not the owner");
    }

    function _assertAllRefused(address caller) internal {
        Call[] memory c = _ownerCalls();
        for (uint256 i = 0; i < c.length; i++) {
            vm.prank(caller);
            (bool ok, bytes memory ret) = diamond.call(c[i].data);
            assertFalse(ok, string.concat(c[i].name, " accepted a non-owner"));
            assertEq(ret, _notTheOwner(), c[i].name);
        }
    }

    function test_everyOwnerFunctionIsRouted() public view {
        Call[] memory c = _ownerCalls();
        for (uint256 i = 0; i < c.length; i++) {
            assertTrue(IDiamondLoupe(diamond).facetAddress(bytes4(c[i].data)) != address(0), c[i].name);
        }
    }

    function test_strangerIsRefusedEverywhere() public {
        _assertAllRefused(stranger);
    }

    /// The owner may fail an argument check, never the owner check.
    function test_ownerIsNeverRefusedAsNotTheOwner() public {
        Call[] memory c = _ownerCalls();
        for (uint256 i = 0; i < c.length; i++) {
            uint256 snap = vm.snapshotState();
            vm.prank(owner);
            (bool ok, bytes memory ret) = diamond.call(c[i].data);
            assertTrue(ok || keccak256(ret) != keccak256(_notTheOwner()), c[i].name);
            vm.revertToState(snap);
        }
    }

    /// The pending owner has no power until it accepts; the owner keeps all of it.
    function test_pendingOwnerCannotAct() public {
        vm.prank(owner);
        AdminFacet(diamond).transferOwnership(next);
        _assertAllRefused(next);
        vm.prank(owner);
        SettlementFacet(diamond).pause();
    }

    /// After a handover the old owner is refused everywhere.
    function test_oldOwnerIsRefusedAfterHandover() public {
        vm.prank(owner);
        AdminFacet(diamond).transferOwnership(next);
        vm.prank(next);
        AdminFacet(diamond).acceptOwnership();
        _assertAllRefused(owner);
        vm.prank(next);
        SettlementFacet(diamond).pause();
    }
}

/// Role gates: only the role's key passes. The owner rotates keys but never
/// acts as the node or the watcher (Decision 1); a stranger and a pending owner
/// are refused too.
contract RoleOnlyTest is FlywheelFixture {
    address internal stranger = address(0x5713A9);
    address internal next = address(0x5AFE);

    function setUp() public override {
        super.setUp();
        AdminFacet(diamond).transferOwnership(next); // pending, never accepted
    }

    function _submit(address caller, uint256 epochId) internal {
        LibLedger.Header memory none = _emptyHeader();
        vm.prank(caller);
        SettlementFacet(diamond).submitEpoch(epochId, LibEntitlement.protocolStateRoot(_emptyRoots()), hex"", 0, 0, none);
    }

    function test_onlySettlementKeySubmits() public {
        LibLedger.Header memory none = _emptyHeader();
        bytes32 psr = LibEntitlement.protocolStateRoot(_emptyRoots());
        address[3] memory refused = [stranger, next, owner];
        for (uint256 i = 0; i < 3; i++) {
            vm.prank(refused[i]);
            vm.expectRevert("not authorized to submit epoch");
            SettlementFacet(diamond).submitEpoch(1, psr, hex"", 0, 0, none);
        }
        _submit(keeper, 1);
    }

    function test_onlySettlementKeyResolvesJobs() public {
        OnChainData memory resp;
        uint256[] memory miners = new uint256[](0);
        address[3] memory refused = [stranger, next, owner];
        for (uint256 i = 0; i < 3; i++) {
            vm.prank(refused[i]);
            vm.expectRevert("not authorized to resolve job");
            JobFacet(diamond).failJob(1, 1, hex"", 0);
            vm.prank(refused[i]);
            vm.expectRevert("not authorized to resolve job");
            JobFacet(diamond).resolveJob(1, bytes32(0), miners, hex"", 0, resp);
        }
        bytes memory gate = abi.encodeWithSignature("Error(string)", "not authorized to resolve job");
        vm.prank(keeper);
        (, bytes memory ret) = diamond.call(abi.encodeCall(JobFacet.failJob, (1, 1, hex"", 0)));
        assertTrue(keccak256(ret) != keccak256(gate), "the key passes the gate");
    }

    function test_onlyGuardianHalts() public {
        address g = address(0x6A2D);
        vm.prank(next);
        AdminFacet(diamond).acceptOwnership();
        vm.prank(next);
        LedgerFacet(diamond).setLedgerGuardian(g);
        address[3] memory refused = [stranger, owner, next]; // owner: the old one; next: the owner now
        for (uint256 i = 0; i < 3; i++) {
            vm.prank(refused[i]);
            vm.expectRevert("ledger: not the guardian");
            LedgerFacet(diamond).guardianHalt();
        }
        vm.prank(g);
        LedgerFacet(diamond).guardianHalt();
    }

    function test_registrationClosedToAllIncludingTheOwner() public {
        address[3] memory refused = [stranger, next, owner];
        for (uint256 i = 0; i < 3; i++) {
            vm.prank(refused[i]);
            vm.expectRevert("validator registration is closed");
            ValidatorRegistryFacet(diamond).registerValidatorProfile(stranger, hex"", hex"", 0);
        }
    }

    function test_recomputeActiveSet_diamondOrOwner() public {
        vm.prank(stranger);
        vm.expectRevert("not the owner");
        ValidatorRegistryFacet(diamond).recomputeActiveSet();
        vm.prank(next);
        vm.expectRevert("not the owner");
        ValidatorRegistryFacet(diamond).recomputeActiveSet();
        ValidatorRegistryFacet(diamond).recomputeActiveSet(); // the owner
        vm.prank(diamond);
        ValidatorRegistryFacet(diamond).recomputeActiveSet(); // from submitEpoch
    }

    function test_strangerCannotRedirectAPayout() public {
        vm.prank(stranger);
        vm.expectRevert("only the miner's registrant");
        SettlementFacet(diamond).setMinerPayoutAddress(bytes32(REG_A), stranger);
    }
}
