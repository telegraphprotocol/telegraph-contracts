// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";

/// Decision 19: a root past its veto window still waits for a positive
/// attestation, so an offline watcher (which sends no veto) cannot let an
/// unverified root through. Tier 2 (the owner here) recovers after review.
contract RootAttestTest is FlywheelFixture {
    address internal guardian = address(0x6A2D);
    address internal stranger = address(0x5713A9);
    LedgerFacet internal L;
    EntitlementFacet internal E;

    function setUp() public override {
        super.setUp();
        vm.store(diamond, LibRootAttest.POSITION, bytes32(0));
        L = LedgerFacet(diamond);
        E = EntitlementFacet(diamond);
        L.setLedgerGuardian(guardian);
        _setDelay(1 hours);
    }

    /// Settles `epochId` with empty roots and proposes its entitlement roots.
    function _settleAndPropose(uint256 epochId) internal returns (uint64 seq) {
        _settle(epochId, LibEntitlement.protocolStateRoot(_emptyRoots()), 0);
        seq = uint64(SettlementFacet(diamond).stateSequence());
        E.publishEntitlementRoots(epochId, _emptyRoots());
    }

    function test_watcherOfflineForTheWholeWindow_nothingActivates() public {
        uint64 seq = _settleAndPropose(1);
        vm.warp(block.timestamp + 30 days); // far past the window, no veto came
        (,,, bool activatable,) = L.ledgerRootState(seq);
        assertFalse(activatable);
        vm.prank(stranger);
        vm.expectRevert("ledger: root not verified");
        L.activateLedger(seq);
        vm.prank(stranger);
        vm.expectRevert("roots not verified");
        E.activateEntitlementRoots(1, _emptyRoots());
        (, uint256 epoch, bool published) = E.entitlementRoots();
        assertFalse(published);
        assertEq(epoch, 0);
        assertEq(L.activeLedgerRoot().seq, 0);
    }

    function test_watcherAttests_thenAnyoneActivatesAfterTheDelay() public {
        uint64 seq = _settleAndPropose(1);
        vm.prank(guardian);
        E.attestRootsThrough(seq);
        assertEq(E.rootsVerifiedThrough(), seq);
        vm.prank(stranger);
        vm.expectRevert("ledger: activation delay not over");
        L.activateLedger(seq);
        vm.warp(block.timestamp + 1 hours);
        vm.prank(stranger);
        E.activateEntitlementRoots(1, _emptyRoots()); // activates the ledger root too
        assertEq(L.activeLedgerRoot().seq, seq);
        (,, bool published) = E.entitlementRoots();
        assertTrue(published);
    }

    function test_tier2RecoversAfterReview() public {
        uint64 seq = _settleAndPropose(1);
        vm.warp(block.timestamp + 2 days);
        vm.expectRevert("ledger: root not verified");
        L.activateLedger(seq);
        E.approveRootsThrough(seq); // the owner: tier 2 through the manager on mainnet
        vm.prank(stranger);
        L.activateLedger(seq);
        vm.prank(stranger);
        E.activateEntitlementRoots(1, _emptyRoots());
        assertEq(L.activeLedgerRoot().seq, seq);
    }

    /// Roots are cumulative: one attestation lets the newest verified root
    /// activate and supersede the older ones left pending.
    function test_laterAttestationSupersedesOlderPendingRoots() public {
        _settleAndPropose(1);
        uint64 seq2 = _settleAndPropose(2);
        vm.warp(block.timestamp + 1 hours);
        vm.prank(guardian);
        E.attestRootsThrough(seq2);
        L.activateLedger(seq2);
        E.activateEntitlementRoots(2, _emptyRoots());
        vm.expectRevert("ledger: root not newer than the active one");
        L.activateLedger(seq2 - 1);
        vm.expectRevert("not newer than the published roots");
        E.activateEntitlementRoots(1, _emptyRoots());
    }

    function test_whoMayAttestAndWhat() public {
        uint64 seq = _settleAndPropose(1);
        address[2] memory notGuardian = [stranger, owner];
        for (uint256 i = 0; i < 2; i++) {
            vm.prank(notGuardian[i]);
            vm.expectRevert("not the guardian");
            E.attestRootsThrough(seq);
        }
        address[2] memory notOwner = [stranger, guardian];
        for (uint256 i = 0; i < 2; i++) {
            vm.prank(notOwner[i]);
            vm.expectRevert("not the owner");
            E.approveRootsThrough(seq);
        }
        vm.startPrank(guardian);
        vm.expectRevert("not settled yet"); // no blank approval of future roots
        E.attestRootsThrough(seq + 1);
        E.attestRootsThrough(seq);
        vm.expectRevert("already verified through");
        E.attestRootsThrough(seq);
        vm.stopPrank();
    }

    /// A veto (the watcher's halt) wins over an attestation.
    function test_vetoedRootStaysVetoedWhenAttested() public {
        uint64 seq = _settleAndPropose(1);
        vm.prank(guardian);
        E.attestRootsThrough(seq);
        vm.prank(guardian);
        L.guardianHalt();
        SettlementFacet(diamond).unpause();
        vm.warp(block.timestamp + 1 hours);
        vm.expectRevert("ledger: root vetoed");
        L.activateLedger(seq);
        vm.expectRevert("epoch roots vetoed");
        E.activateEntitlementRoots(1, _emptyRoots());
    }

    /// Delay 0 (test chains only): roots activate at settlement, no attestation.
    function test_delayZeroNeedsNoAttestation() public {
        _setDelay(0);
        _settle(1, LibEntitlement.protocolStateRoot(_emptyRoots()), 0);
        assertEq(L.activeLedgerRoot().seq, 1);
        assertEq(E.rootsVerifiedThrough(), 0);
    }
}
