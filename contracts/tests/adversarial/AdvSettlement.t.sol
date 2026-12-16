// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./AdvEconBase.sol";

/// Halting, stalling or out-growing settlement: the node key (BLS bypass on),
/// the guardian, the owner and outsiders. Mainnet values: cap 5,000 USDC,
/// default limit 1,000 USDC, delay 6 h, spacing 4 h.
contract AdvSettlementTest is AdvEconBase {
    uint256 internal constant CAP = 5_000 * USDC;
    uint256 internal constant LIMIT = 1_000 * USDC;

    function setUp() public override {
        super.setUp();
        vm.startPrank(owner);
        LedgerFacet(diamond).setLedgerChargeCap(CAP);
        LedgerFacet(diamond).setDefaultChargeLimit(LIMIT);
        vm.stopPrank();
    }

    function _victim(uint256 i) internal pure returns (address) {
        return address(uint160(0x1001 + i));
    }

    /// n victims, each charged `each`, sorted.
    function _charged(uint256 n, uint256 each) internal pure returns (LedgerTree.Leaf[] memory ls) {
        ls = new LedgerTree.Leaf[](n);
        for (uint256 i = 0; i < n; i++) {
            ls[i] = LedgerTree.Leaf(_victim(i), uint64(each), 0);
        }
    }

    function _fundVictims(uint256 n, uint256 each) internal {
        for (uint256 i = 0; i < n; i++) {
            _deposit(_victim(i), each);
        }
    }

    // ── F1: the cap is checked against the active root, so it banks ──────────

    /// F1 / AE-1 (Medium, node key), fixed: the cap counts from the newest
    /// non-vetoed root (challengeLimit's base), not the active one. Two quiet
    /// roots nobody activates no longer bank it: a 3 x cap spike after them is
    /// refused, and one cap over the last quiet root still goes through.
    function test_F1_quietRootsDoNotBankTheCap() public {
        _fundVictims(15, LIMIT);
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        _activateAt(s1);
        _submit(new LedgerTree.Leaf[](0));
        (uint64 s3,) = _submit(new LedgerTree.Leaf[](0));
        assertEq(LedgerFacet(diamond).activeLedgerRoot().seq, s1, "quiet roots wait");

        uint256 snap = vm.snapshotState();
        vm.warp(_now() + 4 hours);
        LibLedger.Header memory h = LedgerTree.header(LedgerTree.build(_charged(15, LIMIT)), 15, 0, _now());
        vm.prank(node);
        vm.expectRevert(bytes("ledger: charge cap exceeded"));
        SettlementFacet(diamond).submitEpoch(++epochN, LibEntitlement.protocolStateRoot(_roots(address(0), 0, 0, 0, 0, 0)), "", 0, 0, h);
        vm.revertToState(snap);

        (uint64 s4,) = _submit(_charged(5, LIMIT));
        assertEq(s4, s3 + 1);
        assertEq(LedgerFacet(diamond).ledgerRoot(s4).charged, CAP, "one cap over the last quiet root");
        uint256 before = _liability();
        _activateAt(s4);
        assertEq(before - _liability(), CAP, "one cap left escrow");
    }

    /// Info (by design, F1 note): vetoed roots count in the multiplier too.
    /// After a guardian halt vetoes two pending roots, the next root may charge
    /// 3 x cap and each account 3 x its limit (challengeLimit's base is the
    /// newest non-vetoed root). Needed so an honest root can carry the usage of
    /// the vetoed periods; the watcher has to judge the size, not the contract.
    function test_F1b_vetoedRootsMultiplyCapAndLimit() public {
        _fundVictims(5, 3 * LIMIT);
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        _activateAt(s1);
        _submit(new LedgerTree.Leaf[](0));
        _submit(new LedgerTree.Leaf[](0));
        vm.prank(guardian);
        LedgerFacet(diamond).guardianHalt();
        vm.prank(owner);
        SettlementFacet(diamond).setPaused(false);

        (uint64 s4, LedgerTree.Node[][] memory T4) = _submit(_charged(5, 3 * LIMIT)); // 15,000 = 3 x cap
        LedgerTree.Leaf[] memory l4 = _charged(5, 3 * LIMIT);
        LibLedger.LeafProof[] memory inRoot = new LibLedger.LeafProof[](1);
        inRoot[0] = LedgerTree.proof(T4, l4, 0);
        vm.expectRevert(bytes("ledger: no violation"));
        LedgerChallengeFacet(diamond).challengeLimit(s4, inRoot, s1, new LibLedger.LeafProof[](0));
        uint256 before = _liability();
        _activateAt(s4);
        assertEq(before - _liability(), 3 * CAP);
    }

    // ── F2: 0 means "no bound" ──────────────────────────────────────────────

    /// F2 / AE-2 (Low, owner mistake), fixed: 0 means "none", not "stop", so
    /// off the test chains the owner can no longer set the cap or the default
    /// limit to 0. Raising them still works; test chains still accept 0.
    function test_F2_zeroCapAndLimitRefusedOnLiveChains() public {
        vm.startPrank(owner);
        vm.expectRevert(bytes("ledger: 0 lifts the bound"));
        LedgerFacet(diamond).setLedgerChargeCap(0);
        vm.expectRevert(bytes("ledger: 0 lifts the bound"));
        LedgerFacet(diamond).setDefaultChargeLimit(0);
        LedgerFacet(diamond).setLedgerChargeCap(2 * CAP);
        LedgerFacet(diamond).setDefaultChargeLimit(2 * LIMIT);
        (,,,, uint256 cap) = LedgerFacet(diamond).ledgerTotals();
        assertEq(cap, 2 * CAP);
        vm.chainId(31337);
        LedgerFacet(diamond).setLedgerChargeCap(0);
        LedgerFacet(diamond).setDefaultChargeLimit(0);
        vm.stopPrank();
        (,,,, cap) = LedgerFacet(diamond).ledgerTotals();
        assertEq(cap, 0, "test chains keep 0 = none");
    }

    // ── Stalls and recovery ─────────────────────────────────────────────────

    /// M2 regression (known, accepted): roots that fail a money check stay
    /// pending; 16 of them fill the ring and submitEpoch stops. An owner veto
    /// (or the missing USDC arriving) restarts settlement.
    function test_ringFullStallRecoversByVeto() public {
        _deposit(victim, 100 * USDC);
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        _activateAt(s1);
        // Credits 1 USDC nobody sent: every later cumulative root carries it.
        for (uint256 i = 0; i < 16; i++) {
            (uint64 s,) = _submit(_ls(_l(victim, 0, 1 * USDC)));
            if (i == 0) {
                vm.warp(_now() + 6 hours);
                vm.expectRevert(bytes("ledger: credits exceed USDC nobody is owed"));
                LedgerFacet(diamond).activateLedger(s);
            }
        }
        vm.warp(_now() + 4 hours);
        LedgerTree.Node[][] memory T = LedgerTree.build(new LedgerTree.Leaf[](0));
        LibLedger.Header memory h = LedgerTree.header(T, 0, 0, _now());
        vm.prank(node);
        vm.expectRevert(bytes("ledger: ring full"));
        SettlementFacet(diamond).submitEpoch(++epochN, bytes32(0), "", 0, 0, h);
        --epochN;

        uint256 latest = SettlementFacet(diamond).stateSequence();
        vm.prank(owner);
        EntitlementFacet(diamond).vetoEntitlementRootsThrough(latest);
        (uint64 sNext,) = _submit(new LedgerTree.Leaf[](0));
        _activateAt(sNext);
        assertEq(SettlementFacet(diamond).stateSequence(), latest + 1);
    }

    /// Guardian halt, owner unpause: the vetoed roots never activate, the next
    /// cumulative root does, and users are paid against it.
    function test_haltThenUnpauseSettlementProgresses() public {
        _deposit(victim, 100 * USDC);
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        _activateAt(s1);
        vm.prank(victim);
        LedgerFacet(diamond).requestWithdraw(100 * USDC);
        vm.warp(_now() + 31 minutes);
        (uint64 s2,) = _submit(_ls(_l(victim, 10 * USDC, 0)));
        vm.prank(guardian);
        LedgerFacet(diamond).guardianHalt();
        vm.warp(_now() + 6 hours);
        vm.expectRevert(bytes("paused"));
        LedgerFacet(diamond).activateLedger(s2);
        vm.prank(owner);
        SettlementFacet(diamond).setPaused(false);
        vm.expectRevert(bytes("ledger: root vetoed"));
        LedgerFacet(diamond).activateLedger(s2);

        LedgerTree.Leaf[] memory ls = _ls(_l(victim, 10 * USDC, 0));
        (uint64 s3, LedgerTree.Node[][] memory T) = _submit(ls);
        _activateAt(s3);
        vm.prank(victim);
        assertEq(LedgerFacet(diamond).executeWithdraw(s3, LedgerTree.proofOf(T, ls, victim)), 90 * USDC);
    }

    /// Outsiders cannot settle, halt, pause, activate early, publish a root
    /// that was not settled, or challenge an honest root.
    function test_outsiderCannotStallOrSettle() public {
        _deposit(victim, 100 * USDC);
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        _activateAt(s1);
        LedgerTree.Leaf[] memory ls = _ls(_l(victim, 10 * USDC, 0));
        (uint64 s2, LedgerTree.Node[][] memory T) = _submit(ls);

        vm.startPrank(attacker);
        LibLedger.Header memory h;
        h.cutoff = uint32(_now());
        vm.expectRevert(bytes("not authorized to submit epoch"));
        SettlementFacet(diamond).submitEpoch(999, bytes32(0), "", 0, 0, h);
        vm.expectRevert(bytes("ledger: not the guardian"));
        LedgerFacet(diamond).guardianHalt();
        vm.expectRevert();
        SettlementFacet(diamond).setPaused(true);
        vm.expectRevert(bytes("ledger: activation delay not over"));
        LedgerFacet(diamond).activateLedger(s2);
        vm.expectRevert(bytes("roots do not match the settled Protocol_State_Root"));
        EntitlementFacet(diamond).publishEntitlementRoots(epochN, _roots(attacker, 1, 0, 0, 0, 0));
        vm.expectRevert(bytes("ledger: no violation"));
        LedgerChallengeFacet(diamond).challengeOverdrawn(s2, LedgerTree.proof(T, ls, 0));
        vm.stopPrank();
        assertFalse(SettlementFacet(diamond).paused());
    }

    /// Paused: the node's money paths stop, the users' exits do not.
    function test_pausedUsersStillExit() public {
        _deposit(victim, 100 * USDC);
        LedgerTree.Leaf[] memory ls = _ls(_l(victim, 0, 0));
        (uint64 s1, LedgerTree.Node[][] memory T) = _submit(ls);
        _activateAt(s1);
        vm.prank(victim);
        LedgerFacet(diamond).requestWithdraw(40 * USDC);
        vm.warp(_now() + 31 minutes);
        ls = _ls(_l(victim, 0, 0));
        (uint64 s2, LedgerTree.Node[][] memory T2) = _submit(ls);
        _activateAt(s2);
        T = T2;

        vm.prank(owner);
        SettlementFacet(diamond).setPaused(true);
        vm.prank(victim);
        assertEq(LedgerFacet(diamond).executeWithdraw(s2, LedgerTree.proofOf(T, ls, victim)), 40 * USDC);
        _deposit(victim, 1 * USDC);
        _fund(attacker, 10 * USDC);
        vm.prank(attacker);
        vm.expectRevert(bytes("paused"));
        JobFacet(diamond).createJob(fxId, _noData(), address(0));
        vm.warp(_now() + 4 hours);
        LibLedger.Header memory h;
        h.cutoff = uint32(_now());
        vm.prank(node);
        vm.expectRevert(bytes("paused"));
        SettlementFacet(diamond).submitEpoch(++epochN, bytes32(0), "", 0, 0, h);
    }

    /// The veto window and activation never overlap: a halt one second before
    /// the end stops the root; activation at the end cannot be undone by a halt.
    function test_vetoAndActivationBoundary() public {
        _deposit(victim, 100 * USDC);
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        _activateAt(s1);
        (uint64 s2,) = _submit(_ls(_l(victim, 10 * USDC, 0)));
        uint256 end = uint256(LedgerFacet(diamond).ledgerRoot(s2).acceptedAt) + 6 hours;

        uint256 snap = vm.snapshotState();
        vm.warp(end - 1);
        vm.prank(guardian);
        LedgerFacet(diamond).guardianHalt();
        vm.prank(owner);
        SettlementFacet(diamond).setPaused(false);
        vm.warp(end);
        vm.expectRevert(bytes("ledger: root vetoed"));
        LedgerFacet(diamond).activateLedger(s2);
        vm.revertToState(snap);

        vm.warp(end);
        LedgerFacet(diamond).activateLedger(s2);
        vm.prank(guardian);
        LedgerFacet(diamond).guardianHalt();
        assertEq(LedgerFacet(diamond).activeLedgerRoot().seq, s2, "a halt never undoes an activation");
        assertEq(_liability(), 90 * USDC);
    }

    /// Info F3 (owner mistake): the delay is read at activation, so cutting it
    /// (24 h -> 6 h) makes roots already pending for 6 h activatable at once.
    function test_F3_delayCutAppliesToPendingRoots() public {
        vm.prank(owner);
        EntitlementFacet(diamond).setEntitlementActivationDelay(24 hours);
        _deposit(victim, 100 * USDC);
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        vm.warp(_now() + 24 hours);
        LedgerFacet(diamond).activateLedger(s1);
        (uint64 s2,) = _submit(_ls(_l(victim, 10 * USDC, 0)));
        vm.warp(_now() + 6 hours);
        vm.expectRevert(bytes("ledger: activation delay not over"));
        LedgerFacet(diamond).activateLedger(s2);
        vm.prank(owner);
        EntitlementFacet(diamond).setEntitlementActivationDelay(6 hours);
        LedgerFacet(diamond).activateLedger(s2);
        assertEq(LedgerFacet(diamond).activeLedgerRoot().seq, s2);
    }

    /// Fuzz: whatever the node key submits after `quiet` unactivated roots, an
    /// accepted root moves at most one cap out of escrow at activation (AE-1).
    function testFuzz_capBoundsWhatOneActivationMoves(uint64 charge, uint8 quiet) public {
        quiet = uint8(bound(quiet, 0, 14));
        uint256 c = bound(charge, 1, 20 * CAP);
        _deposit(victim, c);
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        _activateAt(s1);
        for (uint256 i = 0; i < quiet; i++) {
            _submit(new LedgerTree.Leaf[](0));
        }
        vm.warp(_now() + 4 hours);
        LedgerTree.Leaf[] memory ls = _ls(_l(victim, c, 0));
        LibLedger.Header memory h = LedgerTree.header(LedgerTree.build(ls), 1, 0, _now());
        vm.prank(node);
        try SettlementFacet(diamond).submitEpoch(++epochN, bytes32(0), "", 0, 0, h) {
            uint64 s = uint64(SettlementFacet(diamond).stateSequence());
            assertLe(c, CAP);
            uint256 before = _liability();
            _activateAt(s);
            assertLe(before - _liability(), CAP);
        } catch {
            assertGt(c, CAP);
        }
    }

    /// Info F7 (owner runbook): vetoEntitlementRoots(E) also vetoes newer
    /// epochs only while E's ledger root is still pending (LibLedger.vetoNewer
    /// returns early once it is active, LibLedger.sol:257). A stolen node key
    /// that published bad roots for E and E+1 keeps E+1 alive after a per-epoch
    /// veto; vetoEntitlementRootsThrough stops both.
    function test_F7_perEpochVetoDoesNotCascadeOnceTheLedgerRootIsActive() public {
        _deposit(victim, 100 * USDC);
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        _activateAt(s1);
        LedgerTree.Leaf[] memory ls = _ls(_l(victim, 100 * USDC, 0));
        (uint64 s2,) = _submit(ls);
        _activateAt(s2);
        LibEntitlement.Roots memory bad = _roots(attacker, 40 * USDC, 0, 0, 0, 0);
        (uint64 s3,) = _submit(ls, 0, bad);
        uint256 e3 = epochN;
        vm.warp(_now() + 3 hours); // published late, so its clock runs past the ledger root's
        EntitlementFacet(diamond).publishEntitlementRoots(e3, bad);
        _submit(ls, 0, bad);
        uint256 e4 = epochN;
        EntitlementFacet(diamond).publishEntitlementRoots(e4, bad);
        _activateAt(s3);

        uint256 snap = vm.snapshotState();
        vm.prank(owner);
        EntitlementFacet(diamond).vetoEntitlementRoots(e3);
        vm.warp(_now() + 6 hours);
        vm.expectRevert(bytes("epoch roots vetoed"));
        EntitlementFacet(diamond).activateEntitlementRoots(e3, bad);
        EntitlementFacet(diamond).activateEntitlementRoots(e4, bad);
        assertEq(EntitlementFacet(diamond).claimEvaluatorEntitlement(attacker, 40 * USDC, new bytes32[](0)), 40 * USDC);
        vm.revertToState(snap);

        uint256 latest = SettlementFacet(diamond).stateSequence();
        vm.prank(owner);
        EntitlementFacet(diamond).vetoEntitlementRootsThrough(latest);
        vm.warp(_now() + 6 hours);
        vm.expectRevert(bytes("epoch roots vetoed"));
        EntitlementFacet(diamond).activateEntitlementRoots(e4, bad);
    }

    /// Rounding: every activation splits exactly what it collected; the dust
    /// (at most 2 base units) goes to the validator share.
    function testFuzz_splitIsExactAndDustGoesToTheValidator(uint64 charge) public {
        uint256 c = bound(charge, 1, CAP);
        _deposit(victim, c);
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        _activateAt(s1);
        (uint64 s2,) = _submit(_ls(_l(victim, c, 0)));
        _activateAt(s2);
        (uint256 mIn, uint256 eIn,) = _pools();
        uint256 fees = TreasuryFacet(diamond).protocolFeesOwed();
        assertEq(mIn + eIn + fees, c);
        assertEq(mIn, c * 4000 / 10000);
        assertEq(eIn, c * 4000 / 10000);
        assertLe(fees - c * 2000 / 10000, 2);
    }

    function _noData() internal pure returns (OnChainData memory d) {}
}
