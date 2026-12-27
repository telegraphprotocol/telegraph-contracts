// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";
import "./LedgerTree.sol";
import "../evm/facets/LedgerChallengeFacet.sol";

/// A diamond with the ledger and its challenges, activation delay 1 h.
abstract contract LedgerChallengeBase is FlywheelFixture {
    LedgerFacet internal L;
    LedgerChallengeFacet internal C;
    uint256 internal epoch;

    address internal alice = address(0x1000);
    address internal bob = address(0x2000);
    address internal carol = address(0x3000);

    /// A submitted tree: its levels, its leaves (for proofs) and its sequence.
    struct T {
        LedgerTree.Node[][] L;
        LedgerTree.Leaf[] ls;
        uint64 seq;
    }

    event LedgerRootChallenged(
        uint256 indexed epochId, uint256 indexed seq, uint8 kind, address indexed account, address challenger
    );
    event EntitlementRootsVetoedThrough(uint256 stateSequence);
    event PausedSet(bool paused);

    function setUp() public virtual override {
        super.setUp();
        IDiamondCut.FacetCut[] memory cut = new IDiamondCut.FacetCut[](1);
        cut[0] = IDiamondCut.FacetCut(
            address(new LedgerChallengeFacet()),
            IDiamondCut.FacetCutAction.Add,
            FacetSelectors.getLedgerChallengeSelectors()
        );
        IDiamondCut(diamond).diamondCut(cut, address(0), "");
        L = LedgerFacet(diamond);
        C = LedgerChallengeFacet(diamond);
        _setDelay(1 hours);
    }

    function _now() internal view returns (uint256) {
        return vm.getBlockTimestamp();
    }

    function _fund(address who, uint256 amount) internal {
        usdc.mint(who, amount);
        vm.startPrank(who);
        usdc.approve(diamond, amount);
        L.depositUSDC(amount);
        vm.stopPrank();
    }

    function _l(address a, uint256 c, uint256 r) internal pure returns (LedgerTree.Leaf memory) {
        return LedgerTree.Leaf(a, uint64(c), uint64(r));
    }

    function _ls() internal pure returns (LedgerTree.Leaf[] memory ls) {}

    function _ls(LedgerTree.Leaf memory x) internal pure returns (LedgerTree.Leaf[] memory ls) {
        ls = new LedgerTree.Leaf[](1);
        ls[0] = x;
    }

    function _ls(LedgerTree.Leaf memory x, LedgerTree.Leaf memory y)
        internal
        pure
        returns (LedgerTree.Leaf[] memory ls)
    {
        ls = new LedgerTree.Leaf[](2);
        (ls[0], ls[1]) = (x, y);
    }

    function _submitHeader(LibLedger.Header memory h) internal returns (uint64) {
        vm.prank(keeper);
        SettlementFacet(diamond).submitEpoch(++epoch, LibEntitlement.protocolStateRoot(_emptyRoots()), hex"", 0, 0, h);
        return uint64(SettlementFacet(diamond).stateSequence());
    }

    /// Builds and submits the tree of `ls` (in the order given), cut off now.
    function _root(LedgerTree.Leaf[] memory ls) internal returns (T memory t) {
        (t.ls, t.L) = (ls, LedgerTree.build(ls));
        t.seq = _submitHeader(LedgerTree.header(t.L, ls.length, 0, _now()));
    }

    /// Submits the tree above a padded leaf level with `count` real positions.
    function _rootOf(LedgerTree.Node[] memory leafLevel, uint256 count) internal returns (T memory t) {
        t.L = LedgerTree.fromLeafLevel(leafLevel);
        t.seq = _submitHeader(LedgerTree.header(t.L, count, 0, _now()));
    }

    function _activate(T memory t) internal {
        vm.warp(_now() + 1 hours);
        L.activateLedger(t.seq);
    }

    function _p(T memory t, uint256 i) internal pure returns (LibLedger.LeafProof memory) {
        return LedgerTree.proof(t.L, t.ls, i);
    }

    function _pl(T memory t, uint256 i) internal pure returns (LibLedger.LeafProof[] memory ps) {
        ps = new LibLedger.LeafProof[](1);
        ps[0] = _p(t, i);
    }

    function _of(T memory t, address who) internal pure returns (LibLedger.LeafProof[] memory) {
        return LedgerTree.proofOf(t.L, t.ls, who);
    }

    uint256 internal constant WINDOW = 7 days + 2 days + 30 minutes; // LibLedger.LENIENT_WINDOW

    /// Sets the default limit and waits out the window in which "none" still counted.
    function _defaultLimit(uint256 v) internal {
        L.setDefaultChargeLimit(v);
        vm.warp(_now() + WINDOW);
    }

    function _vetoed(uint64 seq) internal view returns (bool v) {
        (, v,,,) = L.ledgerRootState(seq);
    }

    function _paused() internal view returns (bool) {
        return SettlementFacet(diamond).paused();
    }

    function _expectHalt(uint64 seq, uint8 kind, address who) internal {
        uint256 e = L.ledgerRoot(seq).epochId;
        uint256 s = SettlementFacet(diamond).stateSequence();
        vm.expectEmit(true, true, true, true, diamond);
        emit LedgerRootChallenged(e, seq, kind, who, address(this));
        vm.expectEmit(false, false, false, true, diamond);
        emit EntitlementRootsVetoedThrough(s);
        vm.expectEmit(false, false, false, true, diamond);
        emit PausedSet(true);
    }

    /// Every honest-tree challenge on `t` reverts: kinds 4, 5 and 6 on every node.
    function _shapeAndSumsHold(T memory t) internal {
        uint256 n = t.ls.length;
        for (uint256 i = 0; i + 1 < n; i++) {
            vm.expectRevert("ledger: no violation");
            C.challengeOrder(t.seq, _p(t, i), _p(t, i + 1));
        }
        for (uint256 i = 0; i < t.L[0].length; i++) {
            LedgerTree.Node memory x = t.L[0][i];
            vm.expectRevert("ledger: no violation");
            C.challengeShape(t.seq, uint32(i), x.h, x.c, x.r, LedgerTree.path(t.L, 0, i));
            if (i < n) {
                vm.expectRevert("ledger: no violation");
                C.challengeSum(t.seq, uint32(i), 0, LedgerTree.leafPreimage(t.ls[i]), x.c, x.r, LedgerTree.path(t.L, 0, i));
            }
        }
        for (uint256 k = 1; k < t.L.length; k++) {
            for (uint256 i = 0; i < t.L[k].length; i++) {
                LedgerTree.Node memory x = t.L[k][i];
                bytes memory pre = LedgerTree.preimage(t.L, k, i);
                vm.expectRevert("ledger: no violation");
                C.challengeSum(t.seq, uint32(i), uint8(k), pre, x.c, x.r, LedgerTree.path(t.L, k, i));
            }
        }
    }
}

/// LedgerChallengeFacet (SPEC §9, §16.1): each kind halts on a bad root and
/// reverts "no violation" on its honest twin.
contract LedgerChallengeTest is LedgerChallengeBase {
    LibLedger.LeafProof[] internal none;

    function test_selectorsMatchTheInterface() public pure {
        assertEq(LedgerChallengeFacet.challengeLimit.selector, bytes4(0x9193e2a4));
        assertEq(LedgerChallengeFacet.challengeOverdrawn.selector, bytes4(0x923843ec));
        assertEq(LedgerChallengeFacet.challengeDecrease.selector, bytes4(0x27eb5e2b));
        assertEq(LedgerChallengeFacet.challengeOrder.selector, bytes4(0xf48cfce3));
        assertEq(LedgerChallengeFacet.challengeShape.selector, bytes4(0x2046d0ec));
        assertEq(LedgerChallengeFacet.challengeSum.selector, bytes4(0xe59ddc38));
    }

    // ── When a root can be challenged ────────────────────────────────────────

    function test_window() public {
        _fund(alice, 10 * USDC);
        T memory a = _root(_ls(_l(alice, 20 * USDC, 0))); // overdrawn
        uint256 accepted = _now();
        vm.expectRevert("ledger: root not challengeable");
        C.challengeOverdrawn(a.seq + 1, _p(a, 0)); // not in the ring
        vm.expectRevert("ledger: root not challengeable");
        C.challengeOverdrawn(0, _p(a, 0));
        vm.warp(accepted + 1 hours); // the delay is over
        vm.expectRevert("ledger: root not challengeable");
        C.challengeOverdrawn(a.seq, _p(a, 0));
        vm.warp(accepted + 1 hours - 1);
        _expectHalt(a.seq, LibLedger.KIND_OVERDRAWN, alice);
        C.challengeOverdrawn(a.seq, _p(a, 0));
    }

    function test_vetoedOrSupersededRootsCannotBeChallenged() public {
        _fund(alice, 10 * USDC);
        _fund(bob, 20 * USDC);
        T memory a = _root(_ls(_l(alice, 20 * USDC, 0))); // alice is overdrawn in both
        EntitlementFacet(diamond).vetoEntitlementRoots(epoch);
        vm.expectRevert("ledger: root not challengeable");
        C.challengeOverdrawn(a.seq, _p(a, 0));

        T memory b = _root(_ls(_l(alice, 20 * USDC, 0)));
        _activate(b);
        _setDelay(2 hours); // inside its window again, but active
        vm.expectRevert("ledger: root not challengeable");
        C.challengeOverdrawn(b.seq, _p(b, 0));
    }

    /// A valid challenge vetoes every pending root, never the active one, and
    /// pauses; challenges keep working while paused.
    function test_haltVetoesEveryPendingRoot() public {
        _fund(alice, 10 * USDC);
        T memory a = _root(_ls(_l(alice, 5 * USDC, 0)));
        _activate(a);
        T memory bad = _root(_ls(_l(alice, 20 * USDC, 0)));
        T memory later = _root(_ls(_l(alice, 6 * USDC, 0)));
        SettlementFacet(diamond).pause();
        _expectHalt(bad.seq, LibLedger.KIND_OVERDRAWN, alice);
        C.challengeOverdrawn(bad.seq, _p(bad, 0));
        assertTrue(_paused());
        assertFalse(_vetoed(a.seq), "never the active root");
        assertTrue(_vetoed(bad.seq));
        assertTrue(_vetoed(later.seq), "the key's other roots die too");
        assertEq(L.activeLedgerRoot().seq, a.seq);
        vm.expectRevert("ledger: root not challengeable");
        C.challengeOverdrawn(later.seq, _p(later, 0));

        // The owner unpauses; the next honest root supersedes everything vetoed.
        SettlementFacet(diamond).unpause();
        T memory next = _root(_ls(_l(alice, 6 * USDC, 0)));
        _activate(next);
        assertEq(L.activeLedgerRoot().seq, next.seq);
    }

    // ── Kind 1: limit ────────────────────────────────────────────────────────

    function test_limit() public {
        _defaultLimit(10 * USDC);
        _fund(alice, 100 * USDC);
        _fund(bob, 100 * USDC);
        T memory a = _root(_ls(_l(alice, 5 * USDC, 0)));
        _activate(a);
        // alice +10 (at the limit), bob +10 from no leaf: honest. bob +10 and 1 unit: not.
        T memory r = _root(_ls(_l(alice, 15 * USDC, 0), _l(bob, 10 * USDC, 0)));
        vm.expectRevert("ledger: no violation");
        C.challengeLimit(r.seq, _pl(r, 0), a.seq, _of(a, alice));
        vm.expectRevert("ledger: no violation");
        C.challengeLimit(r.seq, _pl(r, 1), a.seq, _of(a, bob));
        _shapeAndSumsHold(r);

        T memory bad = _root(_ls(_l(alice, 15 * USDC, 0), _l(bob, 20 * USDC + 1, 0)));
        vm.expectRevert("ledger: bad base root"); // r is live: it is the base
        C.challengeLimit(bad.seq, _pl(bad, 1), a.seq, _of(a, bob));
        vm.expectRevert("ledger: invalid proof"); // a proof from another root
        C.challengeLimit(bad.seq, _pl(bad, 1), r.seq, _of(a, bob));
        _expectHalt(bad.seq, LibLedger.KIND_LIMIT, bob);
        C.challengeLimit(bad.seq, _pl(bad, 1), r.seq, _of(r, bob));
    }

    function test_limit_badBaseAndProofs() public {
        _defaultLimit(10 * USDC);
        _fund(alice, 100 * USDC);
        T memory a = _root(_ls(_l(alice, 5 * USDC, 0)));
        _activate(a);
        T memory v = _root(_ls(_l(alice, 50 * USDC, 0)));
        EntitlementFacet(diamond).vetoEntitlementRoots(epoch);
        T memory r = _root(_ls(_l(alice, 26 * USDC, 0)));
        LibLedger.LeafProof[] memory inR = _pl(r, 0);
        vm.expectRevert("ledger: bad base root"); // vetoed
        C.challengeLimit(r.seq, inR, v.seq, _of(v, alice));
        vm.expectRevert("ledger: bad base root"); // below the active root
        C.challengeLimit(r.seq, inR, 0, none);
        vm.expectRevert("ledger: bad base root"); // not below
        C.challengeLimit(r.seq, inR, r.seq, _of(r, alice));
        vm.expectRevert("ledger: invalid proof"); // a member proof only
        C.challengeLimit(r.seq, none, a.seq, _of(a, alice));
        LibLedger.LeafProof[] memory two = new LibLedger.LeafProof[](2);
        (two[0], two[1]) = (inR[0], inR[0]);
        vm.expectRevert("ledger: invalid proof");
        C.challengeLimit(r.seq, two, a.seq, _of(a, alice));
        // The base is the active root, two roots back: 26 − 5 > 10 × 2.
        _expectHalt(r.seq, LibLedger.KIND_LIMIT, alice);
        C.challengeLimit(r.seq, inR, a.seq, _of(a, alice));
    }

    /// Kind 1: the base is never below the active root, even when the 15
    /// roots between it and the challenged one are vetoed (review 11-16).
    function test_limit_baseNeverBelowTheActiveRoot() public {
        _defaultLimit(10 * USDC);
        _fund(alice, 1000 * USDC);
        T memory a = _root(_ls(_l(alice, 500 * USDC, 0)));
        _activate(a);
        uint256 firstBad = epoch + 1;
        for (uint256 i = 1; i <= 15; i++) {
            vm.warp(_now() + 1);
            _root(_ls(_l(alice, 500 * USDC + i, 0)));
        }
        EntitlementFacet(diamond).vetoEntitlementRoots(firstBad); // and every newer one
        vm.warp(_now() + 1);
        T memory r = _root(_ls(_l(alice, 510 * USDC, 0))); // honest: +10 over the active root
        assertEq(r.seq, a.seq + 16);
        vm.expectRevert("ledger: bad base root"); // 510 > 10 x 17 from 0, but 0 is below the active root
        C.challengeLimit(r.seq, _pl(r, 0), 0, none);
        vm.expectRevert("ledger: no violation");
        C.challengeLimit(r.seq, _pl(r, 0), a.seq, _of(a, alice));
        assertFalse(_paused());
    }

    /// Kind 1 across a vetoed root: the base is the newest non-vetoed root,
    /// and the limit counts once per root since it (review I-2).
    function test_limit_acrossAVetoedRoot() public {
        _defaultLimit(10 * USDC);
        _fund(alice, 100 * USDC);
        _fund(bob, 100 * USDC);
        T memory a = _root(_ls(_l(alice, 5 * USDC, 0), _l(bob, 5 * USDC, 0)));
        _activate(a);
        _root(_ls(_l(alice, 50 * USDC, 0), _l(bob, 50 * USDC, 0)));
        EntitlementFacet(diamond).vetoEntitlementRoots(epoch);
        T memory r = _root(_ls(_l(alice, 25 * USDC, 0), _l(bob, 25 * USDC + 1, 0)));
        vm.expectRevert("ledger: no violation");
        C.challengeLimit(r.seq, _pl(r, 0), a.seq, _of(a, alice));
        _expectHalt(r.seq, LibLedger.KIND_LIMIT, bob);
        C.challengeLimit(r.seq, _pl(r, 1), a.seq, _of(a, bob));
    }

    /// No root ever active and every root below vetoed: base 0, no proof.
    function test_limit_noLiveRootBelow() public {
        _defaultLimit(10 * USDC);
        _fund(alice, 100 * USDC);
        _fund(bob, 100 * USDC);
        T memory v = _root(_ls(_l(alice, 50 * USDC, 0)));
        T memory r = _root(_ls(_l(alice, 20 * USDC, 0), _l(bob, 30 * USDC + 1, 0)));
        vm.expectRevert("ledger: bad base root"); // v is live
        C.challengeLimit(r.seq, _pl(r, 1), 0, none);
        EntitlementFacet(diamond).vetoEntitlementRoots(1); // r goes with it
        r = _root(r.ls);
        vm.expectRevert("ledger: bad base root"); // base 0 takes no proof
        C.challengeLimit(r.seq, _pl(r, 1), 0, _of(v, bob));
        vm.expectRevert("ledger: no violation"); // 20 ≤ 10 × 3 roots
        C.challengeLimit(r.seq, _pl(r, 0), 0, none);
        _expectHalt(r.seq, LibLedger.KIND_LIMIT, bob);
        C.challengeLimit(r.seq, _pl(r, 1), 0, none);
    }

    /// Roots that left the ring were vetoed (none ever activated): base 0
    /// still works seventeen roots in.
    function test_limit_baseZeroPastTheRing() public {
        _defaultLimit(10 * USDC);
        _fund(alice, 1000 * USDC);
        for (uint256 i = 0; i < 16; i++) {
            _root(_ls());
        }
        EntitlementFacet(diamond).vetoEntitlementRootsThrough(16);
        T memory r = _root(_ls(_l(alice, 170 * USDC + 1, 0)));
        assertEq(r.seq, 17);
        _expectHalt(r.seq, LibLedger.KIND_LIMIT, alice);
        C.challengeLimit(r.seq, _pl(r, 0), 0, none);
    }

    function test_limit_noLimitNeverTrips() public {
        _fund(alice, 100 * USDC);
        _root(_ls());
        EntitlementFacet(diamond).vetoEntitlementRoots(epoch);
        T memory r = _root(_ls(_l(alice, 100 * USDC, 0)));
        vm.expectRevert("ledger: no violation"); // limit × 2 roots would overflow
        C.challengeLimit(r.seq, _pl(r, 0), 0, none);
    }

    /// A charge below the base is kind 3's business, not kind 1's.
    function test_limit_lowerThanTheBase() public {
        _defaultLimit(10 * USDC);
        _fund(alice, 100 * USDC);
        T memory a = _root(_ls(_l(alice, 20 * USDC, 0)));
        _activate(a);
        T memory r = _root(_ls(_l(alice, 10 * USDC, 0), _l(bob, 10 * USDC, 0)));
        vm.expectRevert("ledger: no violation");
        C.challengeLimit(r.seq, _pl(r, 0), a.seq, _of(a, alice));
    }

    /// Once 16 roots wait above the active root its slot is reused; its kept
    /// copy still serves as kind 3's earlier root and kind 1's base (review 11-16 I1).
    function test_activeRootServesChallengesOnceItsSlotIsReused() public {
        _defaultLimit(10 * USDC);
        _fund(alice, 1000 * USDC);
        _fund(bob, 1000 * USDC);
        T memory a = _root(_ls(_l(alice, 50 * USDC, 0)));
        _activate(a);
        for (uint256 i = 0; i < 15; i++) {
            _root(_ls(_l(alice, 50 * USDC, 0)));
        }
        L.setLedgerGuardian(address(0x6A2D));
        vm.prank(address(0x6A2D));
        L.guardianHalt(); // every root between is vetoed
        SettlementFacet(diamond).unpause();
        T memory r = _root(_ls(_l(alice, 40 * USDC, 0), _l(bob, 200 * USDC, 0)));
        assertEq(r.seq, a.seq + 16, "takes the active root's slot");
        uint256 snap = vm.snapshotState();
        _expectHalt(r.seq, LibLedger.KIND_DECREASE, alice);
        C.challengeDecrease(r.seq, _of(r, alice), a.seq, _p(a, 0));
        vm.revertToState(snap);
        _expectHalt(r.seq, LibLedger.KIND_LIMIT, bob); // 200 > 10 x 16 roots from the active one
        C.challengeLimit(r.seq, _of(r, bob), a.seq, _of(a, bob));
    }

    /// A slot reused by a newer live root is not the root that was there:
    /// neither kind 1's base nor kind 3's earlier root may name it.
    function test_rootsOutOfTheRingNeverCount() public {
        _defaultLimit(10 * USDC);
        _fund(alice, 1000 * USDC);
        for (uint256 i = 0; i < 16; i++) {
            _root(_ls());
        }
        EntitlementFacet(diamond).vetoEntitlementRootsThrough(16);
        T memory r = _root(_ls(_l(alice, 160 * USDC, 0))); // 17: within 10 × 17 from base 0
        T memory e = _root(_ls(_l(alice, 170 * USDC, 0))); // 18 takes seq 2's slot
        vm.expectRevert("ledger: bad base root");
        C.challengeLimit(r.seq, _pl(r, 0), 2, _of(e, alice));
        vm.expectRevert("ledger: no such root");
        C.challengeDecrease(r.seq, _of(r, alice), 2, _p(e, 0));
        vm.expectRevert("ledger: no violation");
        C.challengeLimit(r.seq, _pl(r, 0), 0, none);
    }

    /// An agent that lowers its limit cannot challenge a root built under the
    /// old one: it counts for LENIENT_WINDOW and until a root covering the
    /// change activates. After that, the new one does.
    function test_limit_loweredLimitInsideAndAfterTheWindow() public {
        _fund(alice, 100 * USDC);
        vm.prank(alice);
        L.setMyChargeLimit(20 * USDC);
        vm.warp(_now() + WINDOW);
        T memory r = _root(_ls(_l(alice, 20 * USDC, 0)));
        vm.prank(alice);
        L.setMyChargeLimit(5 * USDC);
        assertEq(L.challengeLimitOf(alice), 20 * USDC);
        vm.expectRevert("ledger: no violation");
        C.challengeLimit(r.seq, _pl(r, 0), 0, none);
        _activate(r);

        vm.warp(_now() + WINDOW);
        assertEq(L.challengeLimitOf(alice), 20 * USDC, "r was cut off before the change");
        T memory q = _root(_ls(_l(alice, 20 * USDC, 0)));
        _activate(q);
        assertEq(L.challengeLimitOf(alice), 5 * USDC);
        T memory s = _root(_ls(_l(alice, 25 * USDC + 1, 0)));
        _expectHalt(s.seq, LibLedger.KIND_LIMIT, alice);
        C.challengeLimit(s.seq, _pl(s, 0), q.seq, _of(q, alice));
    }

    /// GHSA-225c: a stall longer than the window (pause, outage, vetoes) leaves
    /// the old limit in force until a root covering the change activates, so the
    /// next honest root is not challengeable. A root over both limits still halts.
    function test_limit_loweredLimitHoldsUntilACoveringRootActivates() public {
        _fund(alice, 1000 * USDC);
        vm.prank(alice);
        L.setMyChargeLimit(500 * USDC);
        vm.warp(_now() + WINDOW);
        T memory a = _root(_ls(_l(alice, 1 * USDC, 0)));
        _activate(a);
        vm.prank(alice);
        L.setMyChargeLimit(10 * USDC);
        vm.warp(_now() + 9 days + WINDOW);
        assertEq(L.challengeLimitOf(alice), 500 * USDC);
        T memory r = _root(_ls(_l(alice, 501 * USDC, 0)));
        vm.expectRevert("ledger: no violation");
        C.challengeLimit(r.seq, _pl(r, 0), a.seq, _of(a, alice));
        _activate(r);
        assertEq(L.challengeLimitOf(alice), 10 * USDC);
        vm.prank(alice);
        L.setMyChargeLimit(5 * USDC); // a later change keeps the higher limit it replaced
        assertEq(L.challengeLimitOf(alice), 10 * USDC);

        T memory bad = _root(_ls(_l(alice, 511 * USDC + 1, 0)));
        _expectHalt(bad.seq, LibLedger.KIND_LIMIT, alice);
        C.challengeLimit(bad.seq, _pl(bad, 0), r.seq, _of(r, alice));
    }

    // ── Kind 2: overdrawn ────────────────────────────────────────────────────

    function test_overdrawn() public {
        _fund(alice, 50 * USDC);
        T memory r = _root(_ls(_l(alice, 60 * USDC, 10 * USDC))); // 60 ≤ 50 + 10
        vm.expectRevert("ledger: no violation");
        C.challengeOverdrawn(r.seq, _p(r, 0));
        _shapeAndSumsHold(r);
        T memory bad = _root(_ls(_l(alice, 60 * USDC + 1, 10 * USDC)));
        LibLedger.LeafProof memory wrong = _p(bad, 0);
        wrong.charged -= 1;
        vm.expectRevert("ledger: invalid proof");
        C.challengeOverdrawn(bad.seq, wrong);
        _expectHalt(bad.seq, LibLedger.KIND_OVERDRAWN, alice);
        C.challengeOverdrawn(bad.seq, _p(bad, 0));
    }

    /// After a normal withdraw, the next root keeps its charge: no false positive.
    function test_overdrawn_afterAWithdraw() public {
        _fund(alice, 100 * USDC);
        T memory a = _root(_ls(_l(alice, 30 * USDC, 0)));
        _activate(a);
        vm.prank(alice);
        L.requestWithdraw(100 * USDC);
        vm.warp(_now() + 30 minutes);
        T memory cover = _root(_ls(_l(alice, 30 * USDC, 0)));
        _activate(cover);
        vm.prank(alice);
        assertEq(L.executeWithdraw(cover.seq, _of(cover, alice)), 70 * USDC);

        T memory r = _root(_ls(_l(alice, 30 * USDC, 0))); // 30 + 70 ≤ 100
        vm.expectRevert("ledger: no violation");
        C.challengeOverdrawn(r.seq, _p(r, 0));
        T memory bad = _root(_ls(_l(alice, 30 * USDC + 1, 0)));
        _expectHalt(bad.seq, LibLedger.KIND_OVERDRAWN, alice);
        C.challengeOverdrawn(bad.seq, _p(bad, 0));
    }

    /// The fallback charges the pending root's leaf, so the root that follows
    /// the payout (and the late activation) cannot be proven overdrawn.
    function test_overdrawn_afterAFallbackWithdraw() public {
        _fund(alice, 100 * USDC);
        T memory a = _root(_ls());
        _activate(a);
        T memory pending = _root(_ls(_l(alice, 60 * USDC, 0))); // the node dies here
        vm.prank(alice);
        L.requestWithdraw(100 * USDC);
        vm.warp(_now() + 7 days);
        LibLedger.LeafProof[][] memory ps = new LibLedger.LeafProof[][](2);
        (ps[0], ps[1]) = (_of(a, alice), _of(pending, alice));
        vm.prank(alice);
        assertEq(L.executeWithdrawFallback(a.seq, ps), 40 * USDC);

        T memory r = _root(_ls(_l(alice, 60 * USDC, 0))); // the node is back
        vm.expectRevert("ledger: no violation");
        C.challengeOverdrawn(r.seq, _p(r, 0));
        L.activateLedger(pending.seq);
        _activate(r);
        assertEq(L.activeLedgerRoot().seq, r.seq);
        (,,, uint256 e,) = L.ledgerTotals();
        assertEq(e, 0);
    }

    // ── Kind 3: decrease ─────────────────────────────────────────────────────

    function test_decrease() public {
        _fund(alice, 100 * USDC);
        usdc.mint(diamond, 5 * USDC); // x402 USDC behind alice's credit
        T memory a = _root(_ls(_l(alice, 30 * USDC, 5 * USDC), _l(bob, 1, 0)));
        _activate(a);
        T memory r = _root(_ls(_l(alice, 30 * USDC, 5 * USDC), _l(bob, 1, 0)));
        vm.expectRevert("ledger: no violation");
        C.challengeDecrease(r.seq, _of(r, alice), a.seq, _p(a, 0));

        T memory lessCharged = _root(_ls(_l(alice, 30 * USDC - 1, 5 * USDC), _l(bob, 2, 0)));
        vm.expectRevert("ledger: no violation"); // r is live, and r == a
        C.challengeDecrease(lessCharged.seq, _of(lessCharged, bob), r.seq, _p(r, 1));
        _expectHalt(lessCharged.seq, LibLedger.KIND_DECREASE, alice);
        C.challengeDecrease(lessCharged.seq, _of(lessCharged, alice), r.seq, _p(r, 0));
    }

    function test_decrease_creditsAndDroppedLeaves() public {
        _fund(alice, 100 * USDC);
        usdc.mint(diamond, 5 * USDC);
        T memory a = _root(_ls(_l(alice, 30 * USDC, 5 * USDC), _l(bob, 1, 0)));
        _activate(a);
        T memory lessCredited = _root(_ls(_l(alice, 30 * USDC, 5 * USDC - 1), _l(bob, 1, 1)));
        _expectHalt(lessCredited.seq, LibLedger.KIND_DECREASE, alice);
        C.challengeDecrease(lessCredited.seq, _of(lessCredited, alice), a.seq, _p(a, 0));

        SettlementFacet(diamond).unpause();
        T memory dropped = _root(_ls(_l(alice, 30 * USDC + 1, 5 * USDC))); // bob's 1 moved to alice
        _expectHalt(dropped.seq, LibLedger.KIND_DECREASE, bob);
        C.challengeDecrease(dropped.seq, _of(dropped, bob), a.seq, _p(a, 1));
    }

    /// The earlier root must be the active one or a live pending one: a
    /// vetoed root, or one below the active root (vetoed or not), never counts.
    function test_decrease_earlierRootRules() public {
        _fund(alice, 100 * USDC);
        T memory badOld = _root(_ls(_l(alice, 90 * USDC, 0)));
        EntitlementFacet(diamond).vetoEntitlementRoots(epoch);
        T memory a = _root(_ls(_l(alice, 30 * USDC, 0)));
        _activate(a);
        T memory badNew = _root(_ls(_l(alice, 80 * USDC, 0)));
        EntitlementFacet(diamond).vetoEntitlementRoots(epoch);
        T memory r = _root(_ls(_l(alice, 30 * USDC, 0)));
        T memory later = _root(_ls(_l(alice, 31 * USDC, 0)));

        vm.expectRevert("ledger: no such root"); // below the active root, reads unvetoed
        C.challengeDecrease(r.seq, _of(r, alice), badOld.seq, _p(badOld, 0));
        vm.expectRevert("ledger: earlier root vetoed");
        C.challengeDecrease(r.seq, _of(r, alice), badNew.seq, _p(badNew, 0));
        vm.expectRevert("ledger: no such root"); // not earlier
        C.challengeDecrease(r.seq, _of(r, alice), later.seq, _p(later, 0));
        vm.expectRevert("ledger: no violation");
        C.challengeDecrease(r.seq, _of(r, alice), a.seq, _p(a, 0));
    }

    /// An earlier root no longer in the ring cannot be used.
    function test_decrease_evictedEarlierRoot() public {
        _fund(alice, 100 * USDC);
        T memory first = _root(_ls(_l(alice, 30 * USDC, 0)));
        _activate(first);
        T memory r;
        for (uint256 i = 0; i < 16; i++) {
            r = _root(_ls(_l(alice, 30 * USDC, 0)));
            _activate(r);
        }
        T memory low = _root(_ls(_l(alice, 1, 0), _l(bob, 30 * USDC, 0)));
        vm.expectRevert("ledger: no such root");
        C.challengeDecrease(low.seq, _of(low, alice), first.seq, _p(first, 0));
        _expectHalt(low.seq, LibLedger.KIND_DECREASE, alice);
        C.challengeDecrease(low.seq, _of(low, alice), r.seq, _p(r, 0));
    }

    // ── Kind 4: order ────────────────────────────────────────────────────────

    function test_order() public {
        T memory r = _root(_ls(_l(alice, 1, 0), _l(bob, 1, 0)));
        vm.expectRevert("ledger: no violation");
        C.challengeOrder(r.seq, _p(r, 0), _p(r, 1));
        vm.expectRevert("ledger: invalid proof"); // not neighbours in that order
        C.challengeOrder(r.seq, _p(r, 1), _p(r, 0));

        T memory unsorted = _root(_ls(_l(bob, 1, 0), _l(alice, 1, 0)));
        _expectHalt(unsorted.seq, LibLedger.KIND_ORDER, alice);
        C.challengeOrder(unsorted.seq, _p(unsorted, 0), _p(unsorted, 1));
    }

    function test_order_duplicate() public {
        T memory dup = _root(_ls(_l(alice, 1, 0), _l(alice, 2, 0)));
        _expectHalt(dup.seq, LibLedger.KIND_ORDER, alice);
        C.challengeOrder(dup.seq, _p(dup, 0), _p(dup, 1));
    }

    // ── Kind 5: shape ────────────────────────────────────────────────────────

    /// An empty hash among the leaves, whatever its sums (review I-10).
    function test_shape_zeroHashLeafWithSums() public {
        LedgerTree.Node[] memory lv = new LedgerTree.Node[](2);
        lv[0] = LedgerTree.Node(LibLedgerProof.leafHash(alice, 1, 0), 1, 0);
        lv[1] = LedgerTree.Node(0, 7, 0);
        T memory r = _rootOf(lv, 2);
        vm.expectRevert("ledger: no violation");
        C.challengeShape(r.seq, 0, lv[0].h, 1, 0, LedgerTree.path(r.L, 0, 0));
        vm.expectRevert("ledger: invalid proof"); // index 2 aliases position 0
        C.challengeShape(r.seq, 2, lv[0].h, 1, 0, LedgerTree.path(r.L, 0, 0));
        _expectHalt(r.seq, LibLedger.KIND_SHAPE, address(0));
        C.challengeShape(r.seq, 1, 0, 7, 0, LedgerTree.path(r.L, 0, 1));
    }

    function test_shape_zeroHashLeafWithoutSums() public {
        LedgerTree.Node[] memory lv = new LedgerTree.Node[](2);
        lv[1] = LedgerTree.Node(LibLedgerProof.leafHash(alice, 1, 0), 1, 0);
        T memory r = _rootOf(lv, 2);
        _expectHalt(r.seq, LibLedger.KIND_SHAPE, address(0));
        C.challengeShape(r.seq, 0, 0, 0, 0, LedgerTree.path(r.L, 0, 0));
    }

    function test_shape_paddingMustBeEmpty() public {
        LedgerTree.Node[] memory lv = new LedgerTree.Node[](4);
        lv[0] = LedgerTree.Node(LibLedgerProof.leafHash(alice, 1, 0), 1, 0);
        lv[1] = LedgerTree.Node(LibLedgerProof.leafHash(bob, 1, 0), 1, 0);
        lv[2] = LedgerTree.Node(LibLedgerProof.leafHash(carol, 1, 0), 1, 0);
        lv[3] = LedgerTree.Node(keccak256("x"), 0, 0); // a hash in the padding
        T memory r = _rootOf(lv, 3);
        vm.expectRevert("ledger: no violation"); // bob's real leaf
        C.challengeShape(r.seq, 1, lv[1].h, 1, 0, LedgerTree.path(r.L, 0, 1));
        _expectHalt(r.seq, LibLedger.KIND_SHAPE, address(0));
        C.challengeShape(r.seq, 3, lv[3].h, 0, 0, LedgerTree.path(r.L, 0, 3));

        SettlementFacet(diamond).unpause();
        lv[3] = LedgerTree.Node(0, 0, 3); // sums in the padding
        T memory s = _rootOf(lv, 3);
        _expectHalt(s.seq, LibLedger.KIND_SHAPE, address(0));
        C.challengeShape(s.seq, 3, 0, 0, 3, LedgerTree.path(s.L, 0, 3));
    }

    function test_shape_paddingCharge() public {
        LedgerTree.Node[] memory lv = new LedgerTree.Node[](4);
        lv[0] = LedgerTree.Node(LibLedgerProof.leafHash(alice, 1, 0), 1, 0);
        lv[1] = LedgerTree.Node(LibLedgerProof.leafHash(bob, 1, 0), 1, 0);
        lv[2] = LedgerTree.Node(LibLedgerProof.leafHash(carol, 1, 0), 1, 0);
        lv[3] = LedgerTree.Node(0, 4, 0);
        T memory r = _rootOf(lv, 3);
        _expectHalt(r.seq, LibLedger.KIND_SHAPE, address(0));
        C.challengeShape(r.seq, 3, 0, 4, 0, LedgerTree.path(r.L, 0, 3));
    }

    /// An inner node with an empty hash hides a subtree behind made-up sums;
    /// no preimage exists for kind 6, so kind 5 takes it (review 11-16).
    function test_shape_zeroHashInnerNode() public {
        LedgerTree.Leaf[] memory ls = new LedgerTree.Leaf[](4);
        (ls[0], ls[1], ls[2], ls[3]) = (_l(alice, 1, 0), _l(bob, 2, 0), _l(carol, 3, 0), _l(address(0x4000), 4, 0));
        LedgerTree.Node[][] memory t = LedgerTree.build(ls);
        t[1][1] = LedgerTree.Node(0, 50, 0); // phantom charges over a hidden subtree
        LedgerTree.rebuild(t, 1);
        uint64 seq = _submitHeader(LedgerTree.header(t, 4, 0, _now()));
        vm.expectRevert("ledger: no violation"); // the honest inner node beside it
        C.challengeShape(seq, 0, t[1][0].h, t[1][0].c, t[1][0].r, LedgerTree.path(t, 1, 0));
        vm.expectRevert("ledger: no violation"); // the top is the header
        C.challengeShape(seq, 0, t[2][0].h, t[2][0].c, t[2][0].r, "");
        _expectHalt(seq, LibLedger.KIND_SHAPE, address(0));
        C.challengeShape(seq, 1, 0, 50, 0, LedgerTree.path(t, 1, 1));
    }

    /// An empty root's top is (0, 0, 0): honest, not an empty inner node.
    function test_shape_emptyRootHolds() public {
        LibLedger.Header memory h;
        h.cutoff = uint32(_now());
        uint64 seq = _submitHeader(h);
        vm.expectRevert("ledger: no violation");
        C.challengeShape(seq, 0, 0, 0, 0, "");
    }

    function test_shape_honestPadding() public {
        T memory r = _root(_ls(_l(alice, 1, 0), _l(bob, 2, 0)));
        LedgerTree.Leaf[] memory three = new LedgerTree.Leaf[](3);
        (three[0], three[1], three[2]) = (_l(alice, 1, 0), _l(bob, 2, 0), _l(carol, 3, 1));
        T memory s = _root(three);
        _shapeAndSumsHold(r);
        _shapeAndSumsHold(s);
        vm.expectRevert("ledger: invalid proof"); // wrong path length
        C.challengeShape(s.seq, 3, 0, 0, 0, LedgerTree.path(r.L, 0, 1));
        vm.expectRevert("ledger: invalid proof"); // the right sums with a made-up hash
        C.challengeShape(s.seq, 0, 0, 1, 0, LedgerTree.path(s.L, 0, 0));
    }

    // ── Kind 6: sum ──────────────────────────────────────────────────────────

    /// A leaf whose parent claims other sums than its preimage holds.
    function test_sum_leafLevel() public {
        LedgerTree.Leaf[] memory ls = _ls(_l(alice, 5, 1), _l(bob, 2, 0));
        LedgerTree.Node[][] memory t = LedgerTree.build(ls);
        t[0][0].c = 50; // the parent says alice owes 50; her leaf hash says 5
        LedgerTree.rebuild(t, 0);
        T memory r = _rootOf(t[0], 2);
        r.ls = ls;
        bytes memory pre = LedgerTree.leafPreimage(ls[0]);
        vm.expectRevert("ledger: invalid proof"); // the claim must be what climbs
        C.challengeSum(r.seq, 0, 0, pre, 5, 1, LedgerTree.path(r.L, 0, 0));
        vm.expectRevert("ledger: no violation"); // bob's leaf is fine
        C.challengeSum(r.seq, 1, 0, LedgerTree.leafPreimage(ls[1]), 2, 0, LedgerTree.path(r.L, 0, 1));
        _expectHalt(r.seq, LibLedger.KIND_SUM, address(0));
        C.challengeSum(r.seq, 0, 0, pre, 50, 1, LedgerTree.path(r.L, 0, 0));
    }

    function test_sum_innerNode() public {
        LedgerTree.Leaf[] memory ls = new LedgerTree.Leaf[](4);
        (ls[0], ls[1], ls[2], ls[3]) = (_l(alice, 1, 0), _l(bob, 2, 0), _l(carol, 3, 0), _l(address(0x4000), 4, 9));
        LedgerTree.Node[][] memory t = LedgerTree.build(ls);
        t[1][1].r = 1; // children credit 9; the node claims 1
        LedgerTree.rebuild(t, 1);
        T memory r;
        (r.L, r.seq) = (t, _submitHeader(LedgerTree.header(t, 4, 0, _now())));
        vm.expectRevert("ledger: no violation");
        C.challengeSum(r.seq, 0, 1, LedgerTree.preimage(t, 1, 0), t[1][0].c, t[1][0].r, LedgerTree.path(t, 1, 0));
        vm.expectRevert("ledger: invalid proof"); // a 37-byte preimage above the leaves
        C.challengeSum(r.seq, 1, 1, LedgerTree.leafPreimage(ls[2]), t[1][1].c, t[1][1].r, LedgerTree.path(t, 1, 1));
        _expectHalt(r.seq, LibLedger.KIND_SUM, address(0));
        C.challengeSum(r.seq, 1, 1, LedgerTree.preimage(t, 1, 1), 7, 1, LedgerTree.path(t, 1, 1));
    }

    /// At the top the claim is the header's totals.
    function test_sum_headerTotals() public {
        LedgerTree.Leaf[] memory ls = _ls(_l(alice, 5, 0), _l(bob, 2, 0));
        LedgerTree.Node[][] memory t = LedgerTree.build(ls);
        LibLedger.Header memory h = LedgerTree.header(t, 2, 0, _now());
        h.charged = 8; // the leaves sum to 7
        uint64 seq = _submitHeader(h);
        vm.expectRevert("ledger: invalid proof"); // nothing proves against it…
        C.challengeOverdrawn(seq, LedgerTree.proof(t, ls, 0));
        vm.expectRevert("ledger: invalid proof"); // …and the top must climb nowhere
        C.challengeSum(seq, 0, 1, LedgerTree.preimage(t, 1, 0), 8, 0, hex"00");
        vm.expectRevert("ledger: invalid proof"); // above the top
        C.challengeSum(seq, 0, 2, LedgerTree.preimage(t, 1, 0), 8, 0, "");
        vm.expectRevert("ledger: invalid proof"); // a leaf climbs to other totals
        C.challengeShape(seq, 0, t[0][0].h, 5, 0, LedgerTree.path(t, 0, 0));
        _expectHalt(seq, LibLedger.KIND_SUM, address(0));
        C.challengeSum(seq, 0, 1, LedgerTree.preimage(t, 1, 0), 8, 0, "");
    }

    function test_sum_headerCredits() public {
        LedgerTree.Leaf[] memory ls = _ls(_l(alice, 5, 1), _l(bob, 2, 0));
        LedgerTree.Node[][] memory t = LedgerTree.build(ls);
        LibLedger.Header memory h = LedgerTree.header(t, 2, 0, _now());
        h.credited = 2; // the leaves credit 1
        uint64 seq = _submitHeader(h);
        vm.expectRevert("ledger: invalid proof");
        C.challengeShape(seq, 0, t[0][0].h, 5, 1, LedgerTree.path(t, 0, 0));
        _expectHalt(seq, LibLedger.KIND_SUM, address(0));
        C.challengeSum(seq, 0, 1, LedgerTree.preimage(t, 1, 0), 7, 2, "");
    }

    /// Children summing past 2^64-1 are provable: the claim wrapped (review I-10).
    function test_sum_childrenOverflow() public {
        LedgerTree.Leaf[] memory ls = _ls(_l(alice, 1 << 63, 0), _l(bob, 1 << 63, 0));
        LedgerTree.Node[][] memory t = LedgerTree.build(ls); // the top claims 0
        assertEq(LedgerTree.top(t).c, 0);
        uint64 seq = _submitHeader(LedgerTree.header(t, 2, 0, _now()));
        vm.expectRevert(); // climbing from a leaf overflows
        C.challengeOverdrawn(seq, LedgerTree.proof(t, ls, 0));
        _expectHalt(seq, LibLedger.KIND_SUM, address(0));
        C.challengeSum(seq, 0, 1, LedgerTree.preimage(t, 1, 0), 0, 0, "");
    }

    function test_sum_innerPreimageLength() public {
        LedgerTree.Leaf[] memory ls = new LedgerTree.Leaf[](4);
        (ls[0], ls[1], ls[2], ls[3]) = (_l(alice, 1, 0), _l(bob, 2, 0), _l(carol, 3, 0), _l(address(0x4000), 4, 0));
        LedgerTree.Node[][] memory t = LedgerTree.build(ls);
        bytes memory odd = abi.encodePacked(bytes1(0x01), keccak256("a"), uint64(3)); // 41 bytes
        t[1][0] = LedgerTree.Node(keccak256(odd), 3, 0);
        LedgerTree.rebuild(t, 1);
        uint64 seq = _submitHeader(LedgerTree.header(t, 4, 0, _now()));
        // A malformed node preimage cannot run the tag-specific proofs, so the sum
        // challenge HALTS the root instead of reverting (report 2026-12-23, Aghazie F1).
        _expectHalt(seq, LibLedger.KIND_SUM, address(0));
        C.challengeSum(seq, 0, 1, odd, 3, 0, LedgerTree.path(t, 1, 0));
    }

    function test_sum_preimageLength() public {
        LedgerTree.Node[] memory lv = new LedgerTree.Node[](2);
        bytes memory odd = abi.encodePacked(bytes1(0x00), alice, uint64(1)); // 29 bytes
        lv[0] = LedgerTree.Node(keccak256(odd), 1, 0);
        lv[1] = LedgerTree.Node(LibLedgerProof.leafHash(bob, 1, 0), 1, 0);
        T memory r = _rootOf(lv, 2);
        _expectHalt(r.seq, LibLedger.KIND_SUM, address(0));
        C.challengeSum(r.seq, 0, 0, odd, 1, 0, LedgerTree.path(r.L, 0, 0));
    }

    /// Report 2026-12-23 (Aghazie F1): a well-sized leaf with a flipped domain tag
    /// (0x02) used to be unchallengeable — every proof reverted "invalid proof" and
    /// the root activated. challengeSum now halts on the bad tag itself.
    function test_sum_wrongDomainTag_halts() public {
        LedgerTree.Node[] memory lv = new LedgerTree.Node[](2);
        bytes memory evil = abi.encodePacked(bytes1(0x02), alice, uint64(50e6), uint64(0)); // 37 bytes, tag 0x02
        lv[0] = LedgerTree.Node(keccak256(evil), 50e6, 0);
        lv[1] = LedgerTree.Node(LibLedgerProof.leafHash(bob, 1, 0), 1, 0);
        T memory r = _rootOf(lv, 2);
        _expectHalt(r.seq, LibLedger.KIND_SUM, address(0));
        C.challengeSum(r.seq, 0, 0, evil, 50e6, 0, LedgerTree.path(r.L, 0, 0));
    }

    // ── LibLedgerOps boundaries the challenge tests lean on ──────────────────

    /// The largest epoch id submitEpoch takes is accepted: the next one plus the skip bound.
    function test_accept_epochIdAtTheLimit() public {
        LibLedger.Header memory h;
        h.cutoff = uint32(_now());
        bytes32 psr = LibEntitlement.protocolStateRoot(_emptyRoots());
        vm.prank(keeper);
        SettlementFacet(diamond).submitEpoch(LibSettlementOps.MAX_EPOCH_SKIP, psr, hex"", 0, 0, h);
        assertEq(L.ledgerRoot(1).epochId, LibSettlementOps.MAX_EPOCH_SKIP);
    }

    /// A credit below the newer active root's refuses the strict path with its reason.
    function test_activate_creditsDecreasedAgainstANewerActive() public {
        _fund(alice, 100 * USDC);
        usdc.mint(diamond, 5 * USDC);
        T memory a = _root(_ls(_l(alice, 1, 5 * USDC)));
        T memory b = _root(_ls(_l(alice, 1, 3 * USDC))); // accepted: nothing active yet
        _activate(a);
        vm.expectRevert("ledger: totals decreased");
        L.activateLedger(b.seq);
    }

    /// activateEntitlementRoots skips the epoch's ledger root when it is
    /// superseded, and leaves the not-due and vetoed cases to the entitlement checks.
    function test_activateEpoch_leavesTheEntitlementChecksAlone() public {
        _fund(alice, 100 * USDC);
        T memory a = _root(_ls(_l(alice, 1, 0)));
        uint256 ea = epoch;
        EntitlementFacet(diamond).publishEntitlementRoots(ea, _emptyRoots());
        vm.expectRevert("activation delay not over");
        EntitlementFacet(diamond).activateEntitlementRoots(ea, _emptyRoots());
        T memory b = _root(_ls(_l(alice, 2, 0)));
        _activate(b); // supersedes a
        EntitlementFacet(diamond).activateEntitlementRoots(ea, _emptyRoots());
        assertEq(L.activeLedgerRoot().seq, b.seq);
        assertTrue(a.seq < b.seq);

        _root(_ls(_l(alice, 3, 0)));
        uint256 ec = epoch;
        EntitlementFacet(diamond).publishEntitlementRoots(ec, _emptyRoots());
        EntitlementFacet(diamond).vetoEntitlementRoots(ec);
        vm.warp(_now() + 1 hours);
        vm.expectRevert("epoch roots vetoed");
        EntitlementFacet(diamond).activateEntitlementRoots(ec, _emptyRoots());
    }

    // ── Veto cascade ─────────────────────────────────────────────────────────

    /// Vetoing a pending root vetoes every newer one (built on it). Without
    /// that, a root built under a limit since lowered could be proven over the
    /// limit against an older base once its own base was vetoed.
    function test_veto_cascadesToNewerPendingRoots() public {
        _defaultLimit(20 * USDC);
        _fund(alice, 100 * USDC);
        T memory a = _root(_ls(_l(alice, 5 * USDC, 0)));
        _activate(a);
        T memory p = _root(_ls(_l(alice, 10 * USDC, 0)));
        T memory b = _root(_ls(_l(alice, 25 * USDC, 0)));
        uint256 eb = epoch;
        _defaultLimit(10 * USDC); // b stays pending through the window
        T memory r = _root(_ls(_l(alice, 35 * USDC, 0))); // b + 10: honest
        vm.expectRevert("ledger: no violation");
        C.challengeLimit(r.seq, _pl(r, 0), b.seq, _of(b, alice));

        EntitlementFacet(diamond).vetoEntitlementRoots(eb);
        assertTrue(_vetoed(b.seq) && _vetoed(r.seq));
        assertFalse(_vetoed(p.seq), "an older root stays");
        vm.expectRevert("ledger: root not challengeable"); // 35 − 10 > 10 × 2 against p
        C.challengeLimit(r.seq, _pl(r, 0), p.seq, _of(p, alice));
        T memory n = _root(_ls(_l(alice, 20 * USDC, 0)));
        assertFalse(_vetoed(n.seq), "a later root builds on p");
    }

    /// Through a sequence: reaching a pending root reaches every newer one;
    /// reaching only the active root reaches nothing.
    function test_vetoThrough_cascades() public {
        T memory a = _root(_ls());
        _activate(a);
        T memory p1 = _root(_ls());
        T memory p2 = _root(_ls());
        EntitlementFacet(diamond).vetoEntitlementRoots(1); // the active root's epoch
        EntitlementFacet(diamond).vetoEntitlementRootsThrough(a.seq);
        assertFalse(_vetoed(p1.seq) || _vetoed(p2.seq));
        vm.expectEmit(false, false, false, true, diamond);
        emit EntitlementRootsVetoedThrough(p2.seq);
        EntitlementFacet(diamond).vetoEntitlementRootsThrough(p1.seq);
        assertTrue(_vetoed(p2.seq));
        assertFalse(_vetoed(_root(_ls()).seq));
    }

    /// A root that left the ring takes nothing with it.
    function test_veto_evictedRootDoesNotCascade() public {
        for (uint256 i = 0; i < 16; i++) {
            _root(_ls());
        }
        EntitlementFacet(diamond).vetoEntitlementRoots(1); // takes 2..16 with it
        assertTrue(_vetoed(16));
        T memory s17 = _root(_ls()); // takes seq 1's slot
        EntitlementFacet(diamond).vetoEntitlementRoots(1);
        assertFalse(_vetoed(s17.seq));
    }
}
