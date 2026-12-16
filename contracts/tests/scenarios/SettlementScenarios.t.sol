// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../adversarial/AdvEconBase.sol";

/// Settlement scenarios with no earlier test (scenarios-2026-12-15 CATALOGUE.md,
/// "contract" rows), on the mainnet-shaped diamond: chain 1, delay 6 h,
/// spacing 4 h, guardian set, BLS bypass on. Test names carry the row id.
contract SettlementScenariosTest is AdvEconBase {
    address internal evaluator = address(0xE7A1);

    function _noData() internal pure returns (OnChainData memory d) {}

    function _header(uint256 cutoff) internal pure returns (LibLedger.Header memory h) {
        h.cutoff = uint32(cutoff);
    }

    /// The node sends `epochId` with an empty root cut off at `cutoff`, no warp.
    function _send(uint256 epochId, uint256 cutoff) internal {
        vm.prank(node);
        SettlementFacet(diamond).submitEpoch(epochId, bytes32(0), "", 0, 0, _header(cutoff));
    }

    function _expectSend(uint256 epochId, uint256 cutoff, bytes memory reason) internal {
        vm.prank(node);
        vm.expectRevert(reason);
        SettlementFacet(diamond).submitEpoch(epochId, bytes32(0), "", 0, 0, _header(cutoff));
    }

    function _vetoed(uint64 seq) internal view returns (bool v) {
        (, v,,,) = LedgerFacet(diamond).ledgerRootState(seq);
    }

    function _paused() internal view returns (bool) {
        return SettlementFacet(diamond).paused();
    }

    /// Epoch revenue: `who` charged 100 USDC under an active root (40/40/20).
    function _revenue(address who) internal {
        _deposit(who, 100 * USDC);
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        _activateAt(s1);
        (uint64 s2,) = _submit(_ls(_l(who, 100 * USDC, 0)));
        _activateAt(s2);
    }

    // ── submitEpoch refusals ─────────────────────────────────────────────────

    /// C-S06: a block inside the 4 h spacing is refused; at exactly 4 h it goes.
    function test_C_S06_tooSoonAfterTheLastBlock() public {
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        uint256 last = _now();
        vm.warp(last + 4 hours - 1);
        _expectSend(epochN + 1, _now(), bytes("too soon after the last block"));
        vm.prank(owner); // the owner's override is paced too
        vm.expectRevert(bytes("too soon after the last block"));
        SettlementFacet(diamond).submitEpoch(epochN + 1, bytes32(0), "", 0, 0, _header(_now()));
        vm.warp(last + 4 hours);
        _send(++epochN, _now());
        assertEq(SettlementFacet(diamond).stateSequence(), s1 + 1);
    }

    /// C-S02: a settled epoch id never settles again, vetoed or not; the
    /// node moves to the next id.
    function test_C_S02_retryOfASettledOrVetoedEpoch() public {
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        uint256 e1 = epochN;
        vm.warp(_now() + 4 hours);
        _expectSend(e1, _now(), bytes("already settled"));
        vm.prank(owner);
        EntitlementFacet(diamond).vetoEntitlementRoots(e1);
        assertTrue(_vetoed(s1));
        _expectSend(e1, _now(), bytes("already settled"));
        _send(++epochN, _now());
        uint64 s2 = uint64(SettlementFacet(diamond).stateSequence());
        assertEq(s2, s1 + 1);
        assertFalse(_vetoed(s2), "the next id is live");
        _activateAt(s2);
        assertEq(LedgerFacet(diamond).activeLedgerRoot().seq, s2);
    }

    /// C-S14: epoch ids need not be contiguous or ascending: a lower id
    /// settles after a higher one, gets the next sequence, and the restart
    /// mark (nextEpochToSettle) stays at the highest id + 1.
    function test_C_S14_epochIdsOutOfOrder() public {
        vm.warp(_now() + 4 hours);
        _send(10, _now());
        assertEq(SettlementFacet(diamond).nextEpochToSettle(), 11);
        vm.warp(_now() + 4 hours);
        _send(7, _now());
        assertEq(SettlementFacet(diamond).stateSequence(), 2);
        assertEq(LedgerFacet(diamond).ledgerRoot(2).epochId, 7);
        assertEq(SettlementFacet(diamond).nextEpochToSettle(), 11, "a lower id does not move the mark");
        assertTrue(SettlementFacet(diamond).epochSettled(7) && !SettlementFacet(diamond).epochSettled(8));
    }

    /// C-S10: a root built before a pause of more than MAX_STALE (2 days) is
    /// refused after the unpause; rebuilt with a fresh cutoff it goes.
    function test_C_S10_rootHeldThroughALongPauseIsStale() public {
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        _activateAt(s1);
        uint256 built = _now();
        vm.prank(guardian);
        LedgerFacet(diamond).guardianHalt();
        _expectSend(epochN + 1, built, bytes("paused"));
        vm.warp(built + 3 days);
        vm.prank(owner);
        SettlementFacet(diamond).setPaused(false);
        _expectSend(epochN + 1, built, bytes("ledger: root too stale"));
        _send(++epochN, _now() - 1 hours);
        assertEq(SettlementFacet(diamond).stateSequence(), s1 + 1);
    }

    /// C-S13: a charge-cap refusal; the owner raises the cap and the same root goes.
    function test_C_S13_capRefusedThenRaised() public {
        _deposit(victim, 20_000 * USDC);
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        _activateAt(s1);
        vm.warp(_now() + 4 hours);
        LedgerTree.Leaf[] memory ls = _ls(_l(victim, 10_000 * USDC + 1, 0)); // AdvBase cap: 10,000 USDC
        LibLedger.Header memory h = LedgerTree.header(LedgerTree.build(ls), 1, 0, _now());
        vm.prank(node);
        vm.expectRevert(bytes("ledger: charge cap exceeded"));
        SettlementFacet(diamond).submitEpoch(epochN + 1, bytes32(0), "", 0, 0, h);
        vm.prank(owner);
        LedgerFacet(diamond).setLedgerChargeCap(20_000 * USDC);
        vm.prank(node);
        SettlementFacet(diamond).submitEpoch(++epochN, bytes32(0), "", 0, 0, h);
        assertEq(LedgerFacet(diamond).ledgerRoot(s1 + 1).charged, 10_000 * USDC + 1);
    }

    /// C-O01: a node-key rotation. The old key is refused at once; its root
    /// already pending still activates; the new key settles.
    function test_C_O01_settlementKeyRotation() public {
        _deposit(victim, 100 * USDC);
        (uint64 s1,) = _submit(_ls(_l(victim, 1 * USDC, 0)));
        address node2 = address(0x40DF);
        vm.startPrank(owner);
        vm.expectRevert(bytes("zero address"));
        SettlementFacet(diamond).setSettlementOracle(address(0));
        SettlementFacet(diamond).setSettlementOracle(node2);
        vm.stopPrank();
        vm.warp(_now() + 4 hours);
        _expectSend(epochN + 1, _now(), bytes("not authorized to submit epoch"));
        vm.prank(node2);
        SettlementFacet(diamond).submitEpoch(++epochN, bytes32(0), "", 0, 0, _header(_now()));
        _activateAt(s1);
        assertEq(LedgerFacet(diamond).activeLedgerRoot().seq, s1);
    }

    // ── Vetoes ───────────────────────────────────────────────────────────────

    /// C-V08: after a halt, a veto through the same sequence is refused (it
    /// is already vetoed); one past the latest is refused too.
    function test_C_V08_vetoThroughAfterAHalt() public {
        _submit(new LedgerTree.Leaf[](0));
        (uint64 s2,) = _submit(new LedgerTree.Leaf[](0));
        vm.prank(guardian);
        LedgerFacet(diamond).guardianHalt();
        vm.startPrank(owner);
        vm.expectRevert(bytes("already vetoed through"));
        EntitlementFacet(diamond).vetoEntitlementRootsThrough(s2);
        vm.expectRevert(bytes("not settled yet"));
        EntitlementFacet(diamond).vetoEntitlementRootsThrough(s2 + 1);
        vm.stopPrank();
    }

    /// C-V06: the owner vetoes an epoch id before it settles (or types the
    /// wrong id). Its root is accepted vetoed: never challengeable or
    /// activatable, skipped by the cap base; the next epoch is live.
    function test_C_V06_preVetoedEpochAtDelay() public {
        _deposit(victim, 100 * USDC);
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        _activateAt(s1);
        vm.prank(owner);
        EntitlementFacet(diamond).vetoEntitlementRoots(epochN + 1);
        (uint64 s2,) = _submit(_ls(_l(victim, 10 * USDC, 0)));
        (bool inRing, bool vetoed, bool challengeable,,) = LedgerFacet(diamond).ledgerRootState(s2);
        assertTrue(inRing && vetoed);
        assertFalse(challengeable);
        (uint64 s3,) = _submit(_ls(_l(victim, 10 * USDC, 0)));
        assertFalse(_vetoed(s3));
        vm.warp(_now() + 6 hours);
        vm.expectRevert(bytes("ledger: root vetoed"));
        LedgerFacet(diamond).activateLedger(s2);
        LedgerFacet(diamond).activateLedger(s3);
        assertEq(LedgerFacet(diamond).activeLedgerRoot().seq, s3);
    }

    // ── Halt and pause ───────────────────────────────────────────────────────

    /// C-H04: a halt with nothing pending only pauses: the active root is
    /// never vetoed, and after the unpause the next root activates.
    function test_C_H04_haltWithNothingPending() public {
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        _activateAt(s1);
        vm.prank(guardian);
        LedgerFacet(diamond).guardianHalt();
        assertTrue(_paused());
        assertFalse(_vetoed(s1));
        assertEq(LedgerFacet(diamond).activeLedgerRoot().seq, s1);
        vm.prank(owner);
        SettlementFacet(diamond).setPaused(false);
        (uint64 s2,) = _submit(new LedgerTree.Leaf[](0));
        assertFalse(_vetoed(s2));
        _activateAt(s2);
        assertEq(LedgerFacet(diamond).activeLedgerRoot().seq, s2);
    }

    /// C-H06: a halt also vetoes entitlement roots still waiting for epochs
    /// whose ledger root is already active; the next epoch's cumulative
    /// roots supersede them and pay.
    function test_C_H06_haltVetoesWaitingEntitlementRoots() public {
        _revenue(victim);
        LibEntitlement.Roots memory r = _roots(evaluator, 40 * USDC, 0, 0, 40 * USDC, 0);
        (uint64 s3,) = _submit(_ls(_l(victim, 100 * USDC, 0)), 0, r);
        uint256 e3 = epochN;
        EntitlementFacet(diamond).publishEntitlementRoots(e3, r);
        _activateAt(s3); // the ledger root is active; the entitlement roots still wait
        vm.prank(guardian);
        LedgerFacet(diamond).guardianHalt();
        vm.prank(owner);
        SettlementFacet(diamond).setPaused(false);
        vm.warp(_now() + 6 hours);
        vm.expectRevert(bytes("epoch roots vetoed"));
        EntitlementFacet(diamond).activateEntitlementRoots(e3, r);

        _submit(_ls(_l(victim, 100 * USDC, 0)), 0, r);
        uint256 e4 = epochN;
        EntitlementFacet(diamond).publishEntitlementRoots(e4, r);
        vm.warp(_now() + 6 hours);
        EntitlementFacet(diamond).activateEntitlementRoots(e4, r);
        assertEq(EntitlementFacet(diamond).claimEvaluatorEntitlement(evaluator, 40 * USDC, new bytes32[](0)), 40 * USDC);
    }

    /// C-H07: while paused the node's paths stop (settle, roots, job
    /// resolution) but claims of live roots and job cancels still pay.
    function test_C_H07_pausedClaimsAndCancelsStillPay() public {
        _revenue(victim);
        LibEntitlement.Roots memory r = _roots(evaluator, 40 * USDC, 0, 0, 40 * USDC, 0);
        _submit(_ls(_l(victim, 100 * USDC, 0)), 0, r);
        uint256 e3 = epochN;
        EntitlementFacet(diamond).publishEntitlementRoots(e3, r);
        vm.warp(_now() + 6 hours);
        EntitlementFacet(diamond).activateEntitlementRoots(e3, r);

        usdc.mint(attacker, 10 * USDC);
        vm.prank(attacker);
        usdc.approve(diamond, type(uint256).max);
        vm.prank(attacker);
        uint256 job = JobFacet(diamond).createJob(fxId, _noData(), address(0));

        vm.prank(owner);
        SettlementFacet(diamond).setPaused(true);
        assertEq(EntitlementFacet(diamond).claimEvaluatorEntitlement(evaluator, 40 * USDC, new bytes32[](0)), 40 * USDC);
        vm.prank(node);
        vm.expectRevert(bytes("paused"));
        JobFacet(diamond).transitionToTerminal(job, keccak256("a"), address(0xA11), "", 0, _noData());
        vm.expectRevert(bytes("paused"));
        EntitlementFacet(diamond).publishEntitlementRoots(e3, r);
        vm.warp(_now() + 1 hours);
        vm.prank(attacker);
        JobFacet(diamond).cancelJob(job);
        (uint256 dep,,,) = LedgerFacet(diamond).ledgerAccount(attacker);
        assertEq(dep, 1 * USDC, "the job's budget is back in escrow");
        assertEq(TreasuryFacet(diamond).claimProtocolFees(), 60 * USDC, "validator share + treasury shares");
        assertEq(usdc.balanceOf(treasury), 60 * USDC);
        vm.prank(owner);
        EntitlementFacet(diamond).vetoEntitlementRoots(e3 + 1); // vetoes work while paused
        (,, bool vetoed,) = EntitlementFacet(diamond).entitlementProposal(e3 + 1);
        assertTrue(vetoed);
    }

    /// C-H09: a guardian key that keeps halting is replaced by the owner.
    function test_C_H09_compromisedGuardianIsReplaced() public {
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        vm.prank(guardian);
        LedgerFacet(diamond).guardianHalt();
        assertTrue(_vetoed(s1));
        vm.prank(owner);
        SettlementFacet(diamond).setPaused(false);
        (uint64 s2,) = _submit(new LedgerTree.Leaf[](0));
        vm.prank(guardian);
        LedgerFacet(diamond).guardianHalt();
        assertTrue(_vetoed(s2));

        address g2 = address(0x6A2E);
        vm.startPrank(owner);
        LedgerFacet(diamond).setLedgerGuardian(g2);
        SettlementFacet(diamond).setPaused(false);
        vm.stopPrank();
        (uint64 s3,) = _submit(new LedgerTree.Leaf[](0));
        vm.prank(guardian);
        vm.expectRevert(bytes("ledger: not the guardian"));
        LedgerFacet(diamond).guardianHalt();
        _activateAt(s3);
        assertEq(LedgerFacet(diamond).activeLedgerRoot().seq, s3);
    }

    // ── Withdrawals ──────────────────────────────────────────────────────────

    /// C-W05: a request covered only by a root still in its 6 h hold waits:
    /// the active root's cutoff is too early, the held root is not active.
    function test_C_W05_withdrawWaitsForTheHeldRoot() public {
        _deposit(victim, 100 * USDC);
        (uint64 s1, LedgerTree.Node[][] memory T1) = _submit(_ls(_l(victim, 0, 0)));
        _activateAt(s1);
        vm.prank(victim);
        LedgerFacet(diamond).requestWithdraw(100 * USDC);
        LedgerTree.Leaf[] memory ls = _ls(_l(victim, 10 * USDC, 0));
        (uint64 s2, LedgerTree.Node[][] memory T2) = _submit(ls); // cutoff 4 h after the request
        vm.startPrank(victim);
        vm.expectRevert(bytes("Withdrawal locked: wait for the next root"));
        LedgerFacet(diamond).executeWithdraw(s1, LedgerTree.proofOf(T1, _ls(_l(victim, 0, 0)), victim));
        vm.expectRevert(bytes("ledger: stale proof, fetch a new one"));
        LedgerFacet(diamond).executeWithdraw(s2, LedgerTree.proofOf(T2, ls, victim));
        vm.stopPrank();
        _activateAt(s2);
        vm.prank(victim);
        assertEq(LedgerFacet(diamond).executeWithdraw(s2, LedgerTree.proofOf(T2, ls, victim)), 90 * USDC);
    }

    /// C-W08: a pending root whose leaf file is lost blocks the fallback (it
    /// needs a proof per pending root); a guardian halt vetoes it and the
    /// fallback pays against the active root.
    function test_C_W08_missingLeafFileBlocksTheFallbackUntilAHalt() public {
        _deposit(victim, 100 * USDC);
        _deposit(address(0x1001), 1 * USDC);
        LedgerTree.Leaf[] memory l1 = _ls(_l(victim, 0, 0));
        (uint64 s1, LedgerTree.Node[][] memory T1) = _submit(l1);
        _activateAt(s1);
        vm.prank(victim);
        LedgerFacet(diamond).requestWithdraw(100 * USDC);
        _submit(_ls(_l(victim, 5 * USDC, 0), _l(address(0x1001), 1, 0))); // its leaves are lost
        vm.warp(_now() + 7 days);

        LibLedger.LeafProof[][] memory ps = new LibLedger.LeafProof[][](1);
        ps[0] = LedgerTree.proofOf(T1, l1, victim);
        vm.prank(victim);
        vm.expectRevert(bytes("ledger: proofs do not match the pending roots"));
        LedgerFacet(diamond).executeWithdrawFallback(s1, ps);
        LibLedger.LeafProof[][] memory guessed = new LibLedger.LeafProof[][](2);
        (guessed[0], guessed[1]) = (ps[0], ps[0]); // any guess fails against the lost tree
        vm.prank(victim);
        vm.expectRevert(bytes("ledger: invalid proof"));
        LedgerFacet(diamond).executeWithdrawFallback(s1, guessed);

        vm.prank(guardian);
        LedgerFacet(diamond).guardianHalt();
        vm.prank(victim);
        assertEq(LedgerFacet(diamond).executeWithdrawFallback(s1, ps), 100 * USDC);
    }

    /// C-W09 (RISK, data availability): once a root is active, both payout
    /// paths need a proof against it. With its leaf file lost every guess
    /// fails, even after the fallback opens; only a newer root the node
    /// publishes unlocks the account.
    function test_C_W09_lostActiveLeavesBlockBothPaths() public {
        _deposit(victim, 100 * USDC);
        _deposit(address(0x1001), 1 * USDC);
        LedgerTree.Leaf[] memory lost = _ls(_l(victim, 5 * USDC, 0), _l(address(0x1001), 1, 0));
        (uint64 s1, LedgerTree.Node[][] memory T1) = _submit(lost);
        _activateAt(s1);
        vm.prank(victim);
        LedgerFacet(diamond).requestWithdraw(100 * USDC);
        LibLedger.LeafProof memory guess = LedgerTree.proof(T1, lost, 1);
        guess.charged = 0; // what the user believes it was charged
        LibLedger.LeafProof[] memory g = new LibLedger.LeafProof[](1);
        g[0] = guess;
        vm.warp(_now() + 7 days);
        LibLedger.LeafProof[][] memory gs = new LibLedger.LeafProof[][](1);
        gs[0] = g;
        vm.startPrank(victim);
        vm.expectRevert(bytes("Withdrawal locked: wait for the next root"));
        LedgerFacet(diamond).executeWithdraw(s1, g);
        vm.expectRevert(bytes("ledger: invalid proof"));
        LedgerFacet(diamond).executeWithdrawFallback(s1, gs);
        vm.expectRevert(bytes("ledger: invalid proof"));
        LedgerFacet(diamond).executeWithdrawFallback(s1, new LibLedger.LeafProof[][](1));
        vm.stopPrank();

        (uint64 s2, LedgerTree.Node[][] memory T2) = _submit(lost); // the node publishes again
        _activateAt(s2);
        vm.prank(victim);
        assertEq(LedgerFacet(diamond).executeWithdraw(s2, LedgerTree.proofOf(T2, lost, victim)), 95 * USDC);
    }

    /// C-W10: the owner's break-glass emergencyWithdraw takes escrowed USDC:
    /// payouts revert until it is sent back. The accounting never moves.
    function test_C_W10_emergencyWithdrawShortsPayouts() public {
        _deposit(victim, 100 * USDC);
        LedgerTree.Leaf[] memory ls = _ls(_l(victim, 0, 0));
        (uint64 s1,) = _submit(ls);
        _activateAt(s1);
        vm.prank(victim);
        LedgerFacet(diamond).requestWithdraw(100 * USDC);
        (uint64 s2, LedgerTree.Node[][] memory T) = _submit(ls);
        _activateAt(s2);

        vm.prank(owner);
        TreasuryFacet(diamond).emergencyWithdraw(address(usdc), owner, 60 * USDC);
        assertEq(TreasuryFacet(diamond).obligations(address(usdc)), 100 * USDC, "still owed");
        assertLt(_slack(), 0);
        vm.prank(victim);
        vm.expectRevert(bytes("ERC20: transfer amount exceeds balance"));
        LedgerFacet(diamond).executeWithdraw(s2, LedgerTree.proofOf(T, ls, victim));

        vm.prank(owner);
        usdc.transfer(diamond, 60 * USDC);
        vm.prank(victim);
        assertEq(LedgerFacet(diamond).executeWithdraw(s2, LedgerTree.proofOf(T, ls, victim)), 100 * USDC);
    }

    // ── Entitlement roots ────────────────────────────────────────────────────

    /// C-E03: a node retry of a proposal is refused; activating an epoch never
    /// proposed is refused; an epoch not settled cannot be proposed.
    function test_C_E03_reproposedAndUnproposedRoots() public {
        _revenue(victim);
        LibEntitlement.Roots memory r = _roots(evaluator, 40 * USDC, 0, 0, 40 * USDC, 0);
        _submit(_ls(_l(victim, 100 * USDC, 0)), 0, r);
        uint256 e3 = epochN;
        EntitlementFacet(diamond).publishEntitlementRoots(e3, r);
        vm.expectRevert(bytes("roots already proposed"));
        EntitlementFacet(diamond).publishEntitlementRoots(e3, r);
        vm.expectRevert(bytes("activation delay not over"));
        EntitlementFacet(diamond).activateEntitlementRoots(e3, r);
        vm.expectRevert(bytes("epoch not settled"));
        EntitlementFacet(diamond).publishEntitlementRoots(e3 + 1, r);

        _submit(_ls(_l(victim, 100 * USDC, 0)), 0, r);
        vm.warp(_now() + 6 hours);
        vm.expectRevert(bytes("roots not proposed"));
        EntitlementFacet(diamond).activateEntitlementRoots(epochN, r);
        EntitlementFacet(diamond).activateEntitlementRoots(e3, r);
    }
}
