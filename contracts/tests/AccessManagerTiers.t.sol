// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./PrivilegedRoles.t.sol";
import "../script/SetupAccessManager.s.sol";

/// Route C: a DeployProd diamond handed to an AccessManager by
/// SetupAccessManager. Each tier reaches exactly its own functions, tier 1
/// waits 48 h and can be cancelled, permission changes wait 48 h too, and the
/// manager cannot act as the node or the watcher.
contract AccessManagerTiersTest is OwnerCallList, SetupAccessManager {
    address internal root = address(0x1001);
    address internal canceller = address(0x1002);
    address internal econ = address(0x1003);
    address internal brake1 = address(0x1004);
    address internal brake2 = address(0x1005);
    address internal catalog = address(0x1006);
    AccessManager internal m;

    function setUp() public {
        diamond = _buildProd(address(this));
        address[] memory brakes = new address[](2);
        brakes[0] = brake1;
        brakes[1] = brake2;
        m = setup(diamond, Holders(root, canceller, econ, brakes, catalog, 48 hours), address(this));
    }

    function _exec(address who, bytes memory data) internal returns (bool ok) {
        vm.prank(who);
        (ok,) = address(m).call(abi.encodeCall(AccessManager.execute, (diamond, data)));
    }

    function test_handover_deployerKeepsNothing() public view {
        assertEq(AdminFacet(diamond).owner(), address(m));
        (bool deployerAdmin,) = m.hasRole(m.ADMIN_ROLE(), address(this));
        assertFalse(deployerAdmin);
        (bool rootAdmin, uint32 d) = m.hasRole(m.ADMIN_ROLE(), root);
        assertTrue(rootAdmin);
        assertEq(d, 48 hours);
        assertEq(m.getRoleGuardian(ROOT), CANCELLER);
    }

    function test_everyOwnerFunctionHasATier() public view {
        Call[] memory c = _ownerCalls();
        for (uint256 i = 0; i < c.length; i++) {
            uint64 r = m.getTargetFunctionRole(diamond, bytes4(c[i].data));
            assertTrue(r >= ROOT && r <= CATALOG, c[i].name);
        }
    }

    function test_eachTierReachesOnlyItsOwn() public view {
        bytes4[][4] memory tiers = [tier1(), tier2(), tier3(), tier4()];
        address[6] memory who = [root, econ, brake1, catalog, canceller, stranger];
        for (uint256 t = 0; t < 4; t++) {
            for (uint256 j = 0; j < tiers[t].length; j++) {
                for (uint256 h = 0; h < who.length; h++) {
                    (bool immediate, uint32 delay) = m.canCall(who[h], diamond, tiers[t][j]);
                    if (h == t) {
                        assertEq(immediate, t != 0, "own tier: at once, tier 1 after its delay");
                        assertEq(delay, t == 0 ? 48 hours : 0);
                    } else {
                        assertFalse(immediate || delay != 0, "another tier's function");
                    }
                }
            }
        }
        (bool brake2Pauses,) = m.canCall(brake2, diamond, SettlementFacet.pause.selector);
        assertTrue(brake2Pauses);
    }

    /// Review of #493: token/ETH moves and seating a validator are tier 1;
    /// destructive catalog edits are tier 4, not brakes.
    function test_reviewedTierPlacement() public view {
        assertEq(m.getTargetFunctionRole(diamond, AdminFacet.setMachina.selector), ROOT);
        assertEq(m.getTargetFunctionRole(diamond, WalletFacet.reimburseFromSubsidy.selector), ROOT);
        assertEq(m.getTargetFunctionRole(diamond, ValidatorRegistryFacet.approveValidatorSeat.selector), ROOT);
        assertEq(m.getTargetFunctionRole(diamond, MinerRegistryFacet.removeIntent.selector), CATALOG);
        assertEq(m.getTargetFunctionRole(diamond, MinerRegistryFacet.setIntentKinds.selector), CATALOG);
        assertEq(m.getTargetFunctionRole(diamond, IntentCatalogFacet.suspendIntent.selector), EMERGENCY);
    }

    /// Seating a validator: tier 1 approves one manager after 48 h; registration stays closed.
    function test_seatValidatorWaits48h() public {
        bytes memory call = abi.encodeCall(ValidatorRegistryFacet.approveValidatorSeat, (address(0xAAA1), true));
        vm.prank(root);
        m.schedule(diamond, call, 0);
        vm.warp(block.timestamp + 48 hours);
        assertTrue(_exec(root, call));
        assertTrue(ValidatorRegistryFacet(diamond).validatorSeatApproved(address(0xAAA1)));
        assertFalse(ValidatorRegistryFacet(diamond).validatorRegistrationOpen());
    }

    /// Decision 1: pause and unpause apart, both values tried by every role.
    function test_pauseAndUnpause_everyRole() public {
        address[7] memory who = [root, econ, brake1, brake2, catalog, canceller, stranger];
        bytes memory p = abi.encodeCall(SettlementFacet.pause, ());
        bytes memory u = abi.encodeCall(SettlementFacet.unpause, ());
        for (uint256 i = 0; i < who.length; i++) {
            bool isBrake = who[i] == brake1 || who[i] == brake2;
            assertEq(_exec(who[i], p), isBrake, "only tier 3 pauses");
            if (!isBrake) assertTrue(_exec(brake1, p));
            assertTrue(SettlementFacet(diamond).paused());
            assertEq(_exec(who[i], u), who[i] == econ, "only tier 2 unpauses");
            if (who[i] != econ) assertTrue(_exec(econ, u));
            assertFalse(SettlementFacet(diamond).paused());
            // Nobody reaches the diamond around the manager.
            vm.prank(who[i]);
            vm.expectRevert("not the owner");
            SettlementFacet(diamond).pause();
            vm.prank(who[i]);
            vm.expectRevert("not the owner");
            SettlementFacet(diamond).unpause();
        }
    }

    /// #574: tier 3 turns signed approvals off at once; only tier 1 sets the key.
    function test_approvalKey_tier3TurnsItOff_tier1SetsIt() public {
        bytes memory set = abi.encodeCall(MinerRegistryFacet.setRegistrationApprover, (address(0x5160)));
        bytes memory off = abi.encodeCall(MinerRegistryFacet.disableRegistrationApprovals, ());
        vm.prank(root);
        m.schedule(diamond, set, 0);
        vm.warp(vm.getBlockTimestamp() + 48 hours);
        assertTrue(_exec(root, set));
        assertEq(MinerRegistryFacet(diamond).registrationApprover(), address(0x5160));
        address[4] memory not_ = [econ, catalog, address(0x5160), canceller];
        for (uint256 i = 0; i < not_.length; i++) {
            assertFalse(_exec(not_[i], off));
            assertFalse(_exec(not_[i], set));
        }
        assertFalse(_exec(brake1, set), "tier 3 only zeroes it");
        assertTrue(_exec(brake1, off));
        assertEq(MinerRegistryFacet(diamond).registrationApprover(), address(0));
    }

    /// On Base mainnet the canceller is role 6, not 5.
    function test_cancellerRoleOnBaseMainnet() public {
        vm.chainId(8453);
        diamond = _buildProd(address(this));
        address[] memory brakes = new address[](1);
        brakes[0] = brake1;
        AccessManager base = setup(diamond, Holders(root, canceller, econ, brakes, catalog, 48 hours), address(this));
        assertEq(base.getRoleGuardian(ROOT), CANCELLER_MAINNET);
        (bool has,) = base.hasRole(CANCELLER_MAINNET, canceller);
        assertTrue(has);
        (has,) = base.hasRole(CANCELLER, canceller);
        assertFalse(has);
    }

    function test_tier1Waits48h_andTheCancellerCancels() public {
        bytes memory call = abi.encodeCall(TreasuryFacet.setTreasury, (payable(address(0xBEEF))));
        assertFalse(_exec(root, call), "not scheduled");
        vm.prank(root);
        m.schedule(diamond, call, 0);
        vm.warp(block.timestamp + 48 hours - 1);
        assertFalse(_exec(root, call), "too early");
        vm.warp(block.timestamp + 1);
        assertTrue(_exec(root, call));
        assertEq(TreasuryFacet(diamond).getTreasury(), address(0xBEEF));

        bytes memory call2 = abi.encodeCall(TreasuryFacet.setTreasury, (payable(address(0xCAFE))));
        vm.prank(root);
        m.schedule(diamond, call2, 0);
        vm.prank(econ);
        vm.expectRevert();
        m.cancel(root, diamond, call2);
        vm.prank(canceller);
        m.cancel(root, diamond, call2);
        vm.warp(block.timestamp + 48 hours);
        assertFalse(_exec(root, call2), "cancelled");
        assertFalse(_exec(canceller, call2), "the canceller cannot act");
        assertEq(TreasuryFacet(diamond).getTreasury(), address(0xBEEF));
    }

    /// AccessManager permission changes wait 48 h too, and can be cancelled.
    function test_permissionChangesWait48h_andTheCancellerCancels() public {
        address newEcon = address(0x2002);
        vm.prank(root);
        vm.expectRevert();
        m.grantRole(ECON, newEcon, 0);
        bytes memory g = abi.encodeCall(AccessManager.grantRole, (ECON, newEcon, 0));
        vm.prank(root);
        m.schedule(address(m), g, 0);
        vm.warp(block.timestamp + 48 hours - 1);
        vm.prank(root);
        vm.expectRevert();
        m.execute(address(m), g);
        vm.warp(block.timestamp + 1);
        vm.prank(root);
        m.execute(address(m), g);
        (bool has,) = m.hasRole(ECON, newEcon);
        assertTrue(has);

        bytes4[] memory sel = new bytes4[](1);
        sel[0] = SettlementFacet.unpause.selector;
        bytes memory remap = abi.encodeCall(AccessManager.setTargetFunctionRole, (diamond, sel, EMERGENCY));
        vm.prank(root);
        m.schedule(address(m), remap, 0);
        vm.prank(canceller);
        m.cancel(root, address(m), remap);
        vm.warp(block.timestamp + 48 hours);
        vm.prank(root);
        vm.expectRevert();
        m.execute(address(m), remap);
        assertEq(m.getTargetFunctionRole(diamond, sel[0]), ECON);

        // Only the admin changes permissions, even after a wait.
        address[4] memory others = [econ, brake1, catalog, canceller];
        for (uint256 i = 0; i < others.length; i++) {
            vm.prank(others[i]);
            vm.expectRevert();
            m.schedule(address(m), g, 0);
        }
    }

    /// The owner override is gone: even tier 1 through the manager, after
    /// its 48 h, cannot halt as the watcher or settle as the node.
    function test_managerCannotActAsWatcherOrNode() public {
        bytes memory halt = abi.encodeCall(LedgerFacet.guardianHalt, ());
        LibLedger.Header memory h;
        bytes memory settle = abi.encodeCall(SettlementFacet.submitEpoch, (1, bytes32(0), hex"", 0, 0, h));
        vm.startPrank(root);
        m.schedule(diamond, halt, 0);
        m.schedule(diamond, settle, 0);
        vm.warp(block.timestamp + 48 hours);
        vm.expectRevert("ledger: not the guardian");
        m.execute(diamond, halt);
        vm.expectRevert("not authorized to submit epoch");
        m.execute(diamond, settle);
        vm.stopPrank();
    }

    /// Tier 4 approves and revokes collectors.
    function test_catalogRegistersAndRevokesCollectors() public {
        bytes memory reg = abi.encodeCall(IntentRegistryFacet.registerCollector, ("u", bytes32(uint256(1)), stranger));
        assertFalse(_exec(econ, reg));
        assertTrue(_exec(catalog, reg));
        bytes memory dereg = abi.encodeCall(IntentRegistryFacet.deregisterEntity, (1, 1));
        assertFalse(_exec(brake1, dereg));
        assertTrue(_exec(catalog, dereg));
    }
}
