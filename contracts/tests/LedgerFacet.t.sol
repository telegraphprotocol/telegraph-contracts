// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";
import "../evm/libraries/LibLedger.sol";
import "../evm/libraries/LibLedgerProof.sol";

/// A sorted Merkle-sum tree built the way pkg/ledger builds it (SPEC §1.4),
/// with each leaf's positional proof.
library LedgerTestTree {
    struct Leaf {
        address a;
        uint64 c;
        uint64 r;
    }

    function build(Leaf[] memory ls) internal pure returns (bytes32 tree, uint64 C, uint64 R, bytes[] memory paths) {
        uint256 n = ls.length;
        paths = new bytes[](n);
        if (n == 0) return (0, 0, 0, paths);
        uint256 d = LibLedgerProof.depth(n);
        uint256 w = 1 << d;
        bytes32[] memory h = new bytes32[](w);
        uint64[] memory c = new uint64[](w);
        uint64[] memory r = new uint64[](w);
        for (uint256 i = 0; i < n; i++) {
            (h[i], c[i], r[i]) = (LibLedgerProof.leafHash(ls[i].a, ls[i].c, ls[i].r), ls[i].c, ls[i].r);
        }
        for (uint256 level = 0; level < d; level++) {
            for (uint256 i = 0; i < n; i++) {
                uint256 sib = (i >> level) ^ 1;
                paths[i] = abi.encodePacked(paths[i], h[sib], c[sib], r[sib]);
            }
            for (uint256 j = 0; j < w >> (level + 1); j++) {
                (bytes32 lh, uint64 lc, uint64 lr) = (h[2 * j], c[2 * j], r[2 * j]);
                (bytes32 rh, uint64 rc, uint64 rr) = (h[2 * j + 1], c[2 * j + 1], r[2 * j + 1]);
                (h[j], c[j], r[j]) = (LibLedgerProof.nodeHash(lh, lc, lr, rh, rc, rr), lc + rc, lr + rr);
            }
        }
        return (h[0], c[0], r[0], paths);
    }
}

/// Holds one root in its own LibLedger storage, to test the proof code alone.
contract LedgerProofHarness {
    function setRoot(bytes32 tree, uint64 c, uint64 r, uint32 count) external {
        LibLedger.Root storage R = LibLedger.root(1);
        (R.tree, R.charged, R.credited, R.count, R.seq) = (tree, c, r, count, 1);
    }

    function verify(LibLedger.LeafProof calldata p) external view {
        LibLedgerProof.verifyLeaf(LibLedger.root(1), p);
    }

    function resolve(address who, LibLedger.LeafProof[] calldata ps) external view returns (uint64, uint64) {
        return LibLedgerProof.resolve(LibLedger.root(1), who, ps);
    }
}

contract LedgerProofTest is Test {
    LedgerProofHarness internal h = new LedgerProofHarness();
    LedgerTestTree.Leaf[] internal leaves;
    bytes[] internal paths;

    function _set(uint256 n) internal {
        delete leaves;
        for (uint256 i = 0; i < n; i++) {
            leaves.push(LedgerTestTree.Leaf(address(uint160(0x100 * (i + 1))), uint64(10 * (i + 1)), uint64(i)));
        }
        (bytes32 tree, uint64 C, uint64 R, bytes[] memory p) = LedgerTestTree.build(leaves);
        paths = p;
        h.setRoot(tree, C, R, uint32(n));
    }

    function _proof(uint256 i) internal view returns (LibLedger.LeafProof memory) {
        return LibLedger.LeafProof(uint32(i), leaves[i].a, leaves[i].c, leaves[i].r, paths[i]);
    }

    function _one(uint256 i) internal view returns (LibLedger.LeafProof[] memory ps) {
        ps = new LibLedger.LeafProof[](1);
        ps[0] = _proof(i);
    }

    function _two(uint256 i) internal view returns (LibLedger.LeafProof[] memory ps) {
        ps = new LibLedger.LeafProof[](2);
        (ps[0], ps[1]) = (_proof(i), _proof(i + 1));
    }

    function test_depth() public pure {
        uint256[9] memory n = [uint256(1), 2, 3, 4, 5, 8, 9, 16, 17];
        uint256[9] memory d = [uint256(1), 1, 2, 2, 3, 3, 4, 4, 5];
        for (uint256 i = 0; i < n.length; i++) {
            assertEq(LibLedgerProof.depth(n[i]), d[i]);
        }
    }

    /// The preimages are 37 and 97 bytes, tagged 0x00 and 0x01.
    function test_hashPreimages() public pure {
        address a = address(0xA11CE);
        assertEq(
            LibLedgerProof.leafHash(a, 7, 9),
            keccak256(bytes.concat(hex"00", bytes20(a), bytes8(uint64(7)), bytes8(uint64(9))))
        );
        bytes32 x = keccak256("x");
        bytes32 y = keccak256("y");
        assertEq(
            LibLedgerProof.nodeHash(x, 1, 2, y, 3, 4),
            keccak256(
                bytes.concat(hex"01", x, bytes8(uint64(1)), bytes8(uint64(2)), y, bytes8(uint64(3)), bytes8(uint64(4)))
            )
        );
    }

    function test_everyLeafProves() public {
        uint256[7] memory sizes = [uint256(1), 2, 3, 4, 5, 8, 9];
        for (uint256 s = 0; s < sizes.length; s++) {
            _set(sizes[s]);
            for (uint256 i = 0; i < sizes[s]; i++) {
                (uint64 c, uint64 r) = h.resolve(leaves[i].a, _one(i));
                assertEq(c, leaves[i].c);
                assertEq(r, leaves[i].r);
            }
        }
    }

    function test_nonMembersProveZeros() public {
        _set(5);
        (uint64 c, uint64 r) = h.resolve(address(0x1), _one(0)); // below the first
        assertEq(c + r, 0);
        (c, r) = h.resolve(address(0xFFFF), _one(4)); // above the last
        assertEq(c + r, 0);
        (c, r) = h.resolve(address(0x250), _two(1)); // between 0x200 and 0x300
        assertEq(c + r, 0);
        _set(0);
        (c, r) = h.resolve(address(0x250), new LibLedger.LeafProof[](0)); // an empty tree
        assertEq(c + r, 0);
    }

    function test_badProofsRevert() public {
        _set(5);
        LibLedger.LeafProof[] memory ps = _one(2);
        ps[0].charged += 1;
        vm.expectRevert("ledger: invalid proof");
        h.resolve(leaves[2].a, ps);

        ps = _one(2);
        ps[0].index = 3;
        vm.expectRevert("ledger: invalid proof");
        h.resolve(leaves[2].a, ps);

        ps = _one(2);
        ps[0].path = bytes.concat(ps[0].path, bytes1(0));
        vm.expectRevert("ledger: invalid proof");
        h.resolve(leaves[2].a, ps);

        // Not the edge: a middle leaf proves nothing about other accounts.
        vm.expectRevert("ledger: invalid proof");
        h.resolve(address(0x1), _one(2));
        // Neighbours, but the account is not between them.
        vm.expectRevert("ledger: invalid proof");
        h.resolve(address(0x350), _two(1));
        // Not neighbours.
        ps = new LibLedger.LeafProof[](2);
        (ps[0], ps[1]) = (_proof(0), _proof(2));
        vm.expectRevert("ledger: invalid proof");
        h.resolve(address(0x250), ps);
        // An empty tree takes no proof; a full one needs one.
        vm.expectRevert("ledger: invalid proof");
        h.resolve(address(0x250), new LibLedger.LeafProof[](0));
    }
}

/// LedgerFacet and the accept/activate path on a real diamond (SPEC §16.1).
contract LedgerFacetTest is FlywheelFixture {
    LedgerFacet internal L;
    uint256 internal epoch;
    LedgerTestTree.Leaf[] internal tree; // the last root built
    bytes[] internal treePaths;

    address internal alice = address(0x1000);
    address internal bob = address(0x2000);
    address internal carol = address(0x3000);

    event Deposited(address indexed user, uint256 amount);
    event WithdrawCancelled(address indexed user, uint256 amount);
    event WithdrawExecuted(address indexed user, uint256 amount);
    event LedgerRootActivated(
        uint256 indexed epochId, uint256 indexed seq, uint256 chargedDelta, uint256 creditedDelta, uint256 x402Booked
    );
    event LedgerRootActivationFailed(uint256 indexed epochId, uint256 indexed seq, uint8 reason);
    event LedgerChargeCapSet(uint256 cap);
    event LedgerGuardianSet(address guardian);
    event EntitlementRootsVetoedThrough(uint256 stateSequence);
    event PausedSet(bool paused);

    function setUp() public override {
        super.setUp();
        L = LedgerFacet(diamond);
    }

    // ── Helpers ──────────────────────────────────────────────────────────────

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

    function _leaf(address a, uint256 c, uint256 r) internal pure returns (LedgerTestTree.Leaf[] memory ls) {
        ls = new LedgerTestTree.Leaf[](1);
        ls[0] = LedgerTestTree.Leaf(a, uint64(c), uint64(r));
    }

    function _none() internal pure returns (LedgerTestTree.Leaf[] memory ls) {}

    /// The header of a tree of `ls` (sorted), cut off now; keeps it for _proof.
    function _h(LedgerTestTree.Leaf[] memory ls, uint256 booked) internal returns (LibLedger.Header memory h) {
        delete tree;
        for (uint256 i = 0; i < ls.length; i++) {
            tree.push(ls[i]);
        }
        (bytes32 t, uint64 c, uint64 r, bytes[] memory p) = LedgerTestTree.build(ls);
        treePaths = p;
        h = LibLedger.Header(t, c, r, uint64(booked), uint32(ls.length), uint32(_now()));
    }

    function _submitAt(uint256 epochId, LibLedger.Header memory h) internal returns (uint64) {
        vm.prank(keeper);
        SettlementFacet(diamond).submitEpoch(epochId, LibEntitlement.protocolStateRoot(_emptyRoots()), hex"", 0, 0, h);
        return uint64(SettlementFacet(diamond).stateSequence());
    }

    function _submit(LibLedger.Header memory h) internal returns (uint64) {
        return _submitAt(++epoch, h);
    }

    function _expectSubmitRevert(LibLedger.Header memory h, bytes memory reason) internal {
        vm.prank(keeper);
        vm.expectRevert(reason);
        SettlementFacet(diamond).submitEpoch(epoch + 1, bytes32(0), hex"", 0, 0, h);
    }

    function _p(uint256 i) internal view returns (LibLedger.LeafProof memory) {
        return LibLedger.LeafProof(uint32(i), tree[i].a, tree[i].c, tree[i].r, treePaths[i]);
    }

    /// `who`'s proof in the last tree built: its leaf, or an edge leaf or two neighbours.
    function _proof(address who) internal view returns (LibLedger.LeafProof[] memory ps) {
        uint256 n = tree.length;
        if (n == 0) return ps;
        ps = new LibLedger.LeafProof[](1);
        for (uint256 i = 0; i < n; i++) {
            if (tree[i].a == who) {
                ps[0] = _p(i);
                return ps;
            }
        }
        if (who < tree[0].a) ps[0] = _p(0);
        else if (who > tree[n - 1].a) ps[0] = _p(n - 1);
        else {
            ps = new LibLedger.LeafProof[](2);
            for (uint256 i = 0; i + 1 < n; i++) {
                if (tree[i].a < who && who < tree[i + 1].a) (ps[0], ps[1]) = (_p(i), _p(i + 1));
            }
        }
    }

    function _request(address who, uint256 amount) internal {
        vm.prank(who);
        L.requestWithdraw(amount);
    }

    function _activeSeq() internal view returns (uint64) {
        return L.activeLedgerRoot().seq;
    }

    function _liability() internal view returns (uint256 e) {
        (,,, e,) = L.ledgerTotals();
    }

    // ── Deposits and requests ────────────────────────────────────────────────

    function test_deposit_selfAndFor() public {
        _fund(alice, 100 * USDC);
        usdc.mint(bob, 50 * USDC);
        vm.startPrank(bob);
        usdc.approve(diamond, 50 * USDC);
        vm.expectEmit(true, false, false, true, diamond);
        emit Deposited(carol, 50 * USDC);
        L.depositUSDCFor(carol, 50 * USDC);
        vm.stopPrank();

        (uint256 d,,,) = L.ledgerAccount(alice);
        assertEq(d, 100 * USDC);
        (d,,,) = L.ledgerAccount(carol);
        assertEq(d, 50 * USDC);
        (d,,,) = L.ledgerAccount(bob);
        assertEq(d, 0, "the payer gets nothing");
        (uint256 td, uint256 tw,, uint256 e,) = L.ledgerTotals();
        assertEq(td, 150 * USDC);
        assertEq(tw, 0);
        assertEq(e, 150 * USDC);
        assertEq(usdc.balanceOf(diamond), 150 * USDC);
        assertEq(TreasuryFacet(diamond).obligations(address(usdc)), 150 * USDC);
    }

    function test_deposit_reverts() public {
        vm.startPrank(alice);
        vm.expectRevert("Invalid amount");
        L.depositUSDC(0);
        vm.expectRevert("zero beneficiary");
        L.depositUSDCFor(address(0), 1);
        vm.expectRevert("ledger: amount too large");
        L.depositUSDC(uint256(type(uint64).max) + 1);
        vm.stopPrank();
    }

    function test_request_overwrite_cancel() public {
        _fund(alice, 100 * USDC);
        vm.startPrank(alice);
        vm.expectRevert("Invalid amount");
        L.requestWithdraw(0);
        vm.expectRevert("ledger: amount too large");
        L.requestWithdraw(uint256(type(uint64).max) + 1);
        L.requestWithdraw(10 * USDC);
        uint256 t = _now() + 100;
        vm.warp(t);
        L.requestWithdraw(20 * USDC); // replaces the first, and its clock
        (,, uint256 q, uint256 at) = L.ledgerAccount(alice);
        assertEq(q, 20 * USDC);
        assertEq(at, t);
        (uint256 amount, uint256 unlock) = L.pendingWithdrawal(alice);
        assertEq(amount, 20 * USDC);
        assertEq(unlock, t + 7 days, "delay 0: the 7-day fallback");
        (uint256 r, uint256 ra, uint256 need, uint256 fb, bool open) = L.withdrawalStatus(alice);
        assertEq(r, 20 * USDC);
        assertEq(ra, t);
        assertEq(need, t + 30 minutes);
        assertEq(fb, t + 7 days);
        assertFalse(open);

        vm.expectEmit(true, false, false, true, diamond);
        emit WithdrawCancelled(alice, 20 * USDC);
        L.cancelWithdraw();
        (,, q, at) = L.ledgerAccount(alice);
        assertEq(q + at, 0);
        (amount, unlock) = L.pendingWithdrawal(alice);
        assertEq(amount + unlock, 0);
        vm.expectRevert("No pending withdrawal");
        L.cancelWithdraw();
        vm.expectRevert("No pending withdrawal");
        L.executeWithdraw(0, new LibLedger.LeafProof[](0));
        vm.stopPrank();
    }

    // ── executeWithdraw ──────────────────────────────────────────────────────

    function test_execute_memberClampsToBalance() public {
        _fund(alice, 100 * USDC);
        _submit(_h(_leaf(alice, 30 * USDC, 0), 0)); // delay 0: active at once
        _request(alice, 100 * USDC);
        vm.warp(_now() + 30 minutes);
        uint64 s = _submit(_h(_leaf(alice, 30 * USDC, 0), 0));

        vm.expectEmit(true, false, false, true, diamond);
        emit WithdrawExecuted(alice, 70 * USDC);
        vm.prank(alice);
        uint256 paid = L.executeWithdraw(s, _proof(alice));
        assertEq(paid, 70 * USDC);
        assertEq(usdc.balanceOf(alice), 70 * USDC);
        (uint256 d, uint256 w, uint256 q, uint256 at) = L.ledgerAccount(alice);
        assertEq(d, 100 * USDC);
        assertEq(w, 70 * USDC);
        assertEq(q + at, 0, "the request is cleared");
        assertEq(_liability(), 0);
        assertEq(L.ledgerBalance(alice, s, _proof(alice)), 0);
    }

    /// The covering root's cutoff must be REQUEST_LAG past the request: one
    /// second short stays locked.
    function test_execute_lockedUntilACoveringRoot() public {
        _fund(alice, 100 * USDC);
        _request(alice, 40 * USDC);
        uint256 t = _now();
        vm.warp(t + 30 minutes - 1);
        uint64 s = _submit(_h(_none(), 0));
        vm.prank(alice);
        vm.expectRevert("Withdrawal locked: wait for the next root");
        L.executeWithdraw(s, _proof(alice));
        (,,,, bool open) = L.withdrawalStatus(alice);
        assertFalse(open);

        vm.warp(t + 30 minutes);
        s = _submit(_h(_none(), 0));
        (,,,, open) = L.withdrawalStatus(alice);
        assertTrue(open);
        vm.prank(alice);
        assertEq(L.executeWithdraw(s, _proof(alice)), 40 * USDC);
    }

    /// No root ever active: only the fallback opens, and pays deposited − withdrawn.
    function test_execute_noActiveRoot() public {
        _fund(alice, 100 * USDC);
        _request(alice, 100 * USDC);
        uint256 t = _now();
        vm.startPrank(alice);
        vm.expectRevert("Withdrawal locked: wait for the next root");
        L.executeWithdraw(0, new LibLedger.LeafProof[](0));
        LibLedger.LeafProof[][] memory none = new LibLedger.LeafProof[][](1);
        vm.warp(t + 7 days - 1);
        vm.expectRevert("Withdrawal locked: fallback not open yet");
        L.executeWithdrawFallback(0, none);
        vm.warp(t + 7 days);
        assertEq(L.executeWithdrawFallback(0, none), 100 * USDC);
        vm.stopPrank();
    }

    /// Accounts below, between and above the leaves prove zeros.
    function test_execute_nonMembers() public {
        address[3] memory users = [alice, bob, carol];
        for (uint256 i = 0; i < 3; i++) {
            _fund(users[i], 10 * USDC);
            _request(users[i], 10 * USDC);
        }
        _fund(address(0x1500), 5 * USDC);
        _fund(address(0x2500), 5 * USDC);
        vm.warp(_now() + 30 minutes);
        LedgerTestTree.Leaf[] memory ls = new LedgerTestTree.Leaf[](2);
        ls[0] = LedgerTestTree.Leaf(address(0x1500), 1, 0);
        ls[1] = LedgerTestTree.Leaf(address(0x2500), 2, 0);
        uint64 s = _submit(_h(ls, 0));
        for (uint256 i = 0; i < 3; i++) {
            LibLedger.LeafProof[] memory ps = _proof(users[i]);
            assertEq(ps.length, i == 1 ? 2 : 1);
            vm.prank(users[i]);
            assertEq(L.executeWithdraw(s, ps), 10 * USDC);
        }
    }

    function test_execute_wrongLeafAndStaleSeq() public {
        _fund(alice, 10 * USDC);
        _fund(bob, 10 * USDC);
        _request(alice, 10 * USDC);
        _request(bob, 10 * USDC);
        vm.warp(_now() + 30 minutes);
        LedgerTestTree.Leaf[] memory ls = new LedgerTestTree.Leaf[](3);
        ls[0] = LedgerTestTree.Leaf(address(0x1500), 1, 0);
        ls[1] = LedgerTestTree.Leaf(address(0x2500), 1, 0);
        ls[2] = LedgerTestTree.Leaf(address(0x3500), 1, 0);
        _fund(address(0x1500), 1);
        uint64 s = _submit(_h(ls, 0));
        // alice shows a middle leaf, bob the first: neither proves them.
        vm.prank(alice);
        vm.expectRevert("ledger: invalid proof");
        L.executeWithdraw(s, _proof(address(0x2500)));
        vm.prank(bob);
        vm.expectRevert("ledger: invalid proof");
        L.executeWithdraw(s, _proof(address(0x1500)));
        // A newer root activates between fetching the proof and sending it.
        LibLedger.LeafProof[] memory old = _proof(alice);
        _submit(_h(ls, 0));
        vm.prank(alice);
        vm.expectRevert("ledger: stale proof, fetch a new one");
        L.executeWithdraw(s, old);
    }

    function test_execute_nothingToWithdrawKeepsTheRequest() public {
        _fund(alice, 10 * USDC);
        _submit(_h(_leaf(alice, 10 * USDC, 0), 0));
        _request(alice, 5 * USDC);
        vm.warp(_now() + 30 minutes);
        uint64 s = _submit(_h(_leaf(alice, 10 * USDC, 0), 0));
        vm.prank(alice);
        vm.expectRevert("Nothing to withdraw");
        L.executeWithdraw(s, _proof(alice));
        (,, uint256 q,) = L.ledgerAccount(alice);
        assertEq(q, 5 * USDC);
    }

    /// An overdrawn account (a bad root activated) is never paid from others'
    /// USDC: the payout stops at what all depositors are owed.
    function test_execute_clampsToEscrowLiability() public {
        _fund(alice, 100 * USDC);
        _submit(_h(_leaf(bob, 60 * USDC, 0), 0)); // bob never deposited
        assertEq(_liability(), 40 * USDC);
        _request(alice, 100 * USDC);
        vm.warp(_now() + 30 minutes);
        uint64 s = _submit(_h(_leaf(bob, 60 * USDC, 0), 0));
        vm.prank(alice);
        assertEq(L.executeWithdraw(s, _proof(alice)), 40 * USDC);
        assertEq(_liability(), 0);
    }

    /// Lifetime flow past uint64 does not lock deposits (GHSA-wvmv): only
    /// what escrow holds is capped.
    function test_deposit_recycledCapitalDoesNotFillTheCap() public {
        uint256 big = uint256(type(uint64).max) - 10;
        _fund(alice, big);
        _request(alice, big);
        vm.warp(_now() + 30 minutes);
        uint64 s = _submit(_h(_none(), 0));
        vm.prank(alice);
        assertEq(L.executeWithdraw(s, _proof(alice)), big);
        assertEq(_liability(), 0);

        _fund(bob, 100 * USDC);
        (uint256 td, uint256 tw,, uint256 e,) = L.ledgerTotals();
        assertEq(td - tw, 100 * USDC);
        assertEq(e, 100 * USDC);
    }

    /// Users keep their money while the diamond is paused.
    function test_usersAreNotPaused() public {
        SettlementFacet(diamond).pause();
        _fund(alice, 10 * USDC);
        _request(alice, 4 * USDC);
        vm.prank(alice);
        L.cancelWithdraw();
        _request(alice, 4 * USDC);
        vm.prank(alice);
        L.setMyChargeLimit(1);
        vm.warp(_now() + 7 days);
        vm.prank(alice);
        assertEq(L.executeWithdrawFallback(0, new LibLedger.LeafProof[][](1)), 4 * USDC);
    }

    // ── The fallback ─────────────────────────────────────────────────────────

    /// The fallback pays against the active root less what pending roots
    /// charge: they may still activate after the payout (review IF-1).
    function test_fallback_chargesPendingRoots() public {
        _setDelay(1 hours);
        _fund(alice, 100 * USDC);
        uint64 s1 = _submit(_h(_none(), 0));
        vm.warp(_now() + 1 hours);
        L.activateLedger(s1);
        LibLedger.LeafProof[] memory inActive = _proof(alice);
        uint64 s2 = _submit(_h(_leaf(alice, 60 * USDC, 0), 0));
        LibLedger.LeafProof[] memory inPending = _proof(alice);
        SettlementFacet(diamond).pause(); // s2 cannot activate
        _request(alice, 100 * USDC);
        uint256 t = _now();
        vm.warp(t + 7 days);

        LibLedger.LeafProof[][] memory ps = new LibLedger.LeafProof[][](1);
        ps[0] = inActive;
        vm.startPrank(alice);
        vm.expectRevert("ledger: proofs do not match the pending roots");
        L.executeWithdrawFallback(s1, ps);
        ps = new LibLedger.LeafProof[][](3);
        (ps[0], ps[1]) = (inActive, inPending);
        vm.expectRevert("ledger: proofs do not match the pending roots");
        L.executeWithdrawFallback(s1, ps);
        ps = new LibLedger.LeafProof[][](2);
        (ps[0], ps[1]) = (inActive, inPending);
        vm.expectRevert("ledger: stale proof, fetch a new one");
        L.executeWithdrawFallback(s2, ps);
        assertEq(L.executeWithdrawFallback(s1, ps), 40 * USDC);
        vm.stopPrank();

        SettlementFacet(diamond).unpause();
        L.activateLedger(s2);
        assertEq(_liability(), 0, "the late charge lands on what the payout left");
    }

    /// A vetoed pending root takes no proof and charges nothing.
    function test_fallback_skipsVetoedRoots() public {
        _setDelay(1 hours);
        _fund(alice, 100 * USDC);
        _submit(_h(_leaf(alice, 60 * USDC, 0), 0));
        EntitlementFacet(diamond).vetoEntitlementRoots(epoch);
        _request(alice, 100 * USDC);
        vm.warp(_now() + 7 days);
        vm.prank(alice);
        assertEq(L.executeWithdrawFallback(0, new LibLedger.LeafProof[][](1)), 100 * USDC);
    }

    /// A long activation delay pushes the fallback past any root built
    /// before the request could still be challenged.
    function test_fallback_longDelay() public {
        _setDelay(7 days);
        _fund(alice, 10 * USDC);
        _request(alice, 10 * USDC);
        uint256 t = _now();
        uint256 fb = t + 7 days + 2 days + 30 minutes + 1 days;
        (, uint256 unlock) = L.pendingWithdrawal(alice);
        assertEq(unlock, fb);
        vm.startPrank(alice);
        vm.warp(fb - 1);
        vm.expectRevert("Withdrawal locked: fallback not open yet");
        L.executeWithdrawFallback(0, new LibLedger.LeafProof[][](1));
        vm.warp(fb);
        assertEq(L.executeWithdrawFallback(0, new LibLedger.LeafProof[][](1)), 10 * USDC);
        vm.stopPrank();
    }

    // ── accept ───────────────────────────────────────────────────────────────

    function test_accept_cutoffChecks() public {
        _setDelay(1 hours);
        LibLedger.Header memory h = _h(_none(), 0);
        h.cutoff = uint32(_now() + 1);
        _expectSubmitRevert(h, "ledger: cutoff in the future");
        h.cutoff = uint32(_now() - 2 days - 1);
        _expectSubmitRevert(h, "ledger: root too stale");
        h.cutoff = uint32(_now() - 2 days);
        _submit(h);
        h.cutoff = uint32(_now() - 1 days);
        uint64 s = _submit(h);
        vm.warp(_now() + 1 hours);
        L.activateLedger(s);
        h.cutoff -= 1;
        _expectSubmitRevert(h, "ledger: cutoff before the active root's");
        h.cutoff += 1;
        _submit(h);
    }

    /// The cutoff is checked against the active root, like the totals: a
    /// vetoed root's cutoff never binds the next root (review 11-16 M1).
    function test_accept_vetoedRootDoesNotPinTheCutoff() public {
        _fund(alice, 100 * USDC);
        _setDelay(1 hours);
        vm.warp(_now() + 10 hours);
        _submit(_h(_none(), 0)); // a stolen key's root, cut off now
        EntitlementFacet(diamond).vetoEntitlementRoots(epoch);
        LibLedger.Header memory h = _h(_leaf(alice, 5, 0), 0);
        h.cutoff = uint32(_now() - 2 hours); // the honest node's oldest unfolded delivery
        vm.warp(_now() + 1);
        uint64 s = _submit(h);
        assertEq(L.ledgerRoot(s).cutoff, h.cutoff);
    }

    function test_accept_shapeChecks() public {
        LibLedger.Header memory h = _h(_none(), 0);
        h.charged = 1;
        _expectSubmitRevert(h, "ledger: empty tree with totals");
        h = _h(_none(), 0);
        h.tree = keccak256("x");
        _expectSubmitRevert(h, "ledger: empty tree with totals");
        h = _h(_leaf(alice, 1, 0), 0);
        h.tree = 0;
        _expectSubmitRevert(h, "ledger: bad header");
        h = _h(_none(), 0);
        vm.prank(keeper);
        vm.expectRevert("epoch id over uint32"); // submitEpoch's bound comes before the ledger's uint40 one (audit N3)
        SettlementFacet(diamond).submitEpoch(uint256(type(uint40).max) + 1, bytes32(0), hex"", 0, 0, h);
    }

    function test_accept_totalsMayNotFallBelowTheActiveRoot() public {
        _fund(alice, 100 * USDC);
        usdc.mint(diamond, 10 * USDC); // x402 USDC
        _submit(_h(_leaf(alice, 10, 10), 10));
        _expectSubmitRevert(_h(_leaf(alice, 9, 10), 10), "ledger: totals decreased");
        _expectSubmitRevert(_h(_leaf(alice, 10, 9), 10), "ledger: totals decreased");
        _expectSubmitRevert(_h(_leaf(alice, 10, 10), 9), "ledger: totals decreased");
        _submit(_h(_leaf(alice, 10, 10), 10));
    }

    /// The cap allows `cap` per root since the newest non-vetoed one.
    function test_accept_chargeCap() public {
        _fund(alice, 100 * USDC);
        vm.expectEmit(false, false, false, true, diamond);
        emit LedgerChargeCapSet(10);
        L.setLedgerChargeCap(10);
        _submit(_h(_leaf(alice, 10, 0), 0)); // seq 1, active at once
        _setDelay(1 hours);
        _expectSubmitRevert(_h(_leaf(alice, 21, 0), 0), "ledger: charge cap exceeded");
        _submit(_h(_leaf(alice, 20, 0), 0)); // seq 2, pending
        _expectSubmitRevert(_h(_leaf(alice, 31, 0), 0), "ledger: charge cap exceeded");
        _submit(_h(_leaf(alice, 30, 0), 0)); // seq 3: 10 over pending seq 2
        vm.expectRevert("ledger: amount too large");
        L.setLedgerChargeCap(uint256(type(uint64).max) + 1);
        (,,,, uint256 cap) = L.ledgerTotals();
        assertEq(cap, 10);
    }

    /// AE-1: the cap counts from the newest non-vetoed root. An honest root may
    /// still undercut a pending one (only increases count); vetoed roots are
    /// skipped and their seqs add room.
    function test_accept_chargeCapBase() public {
        _fund(alice, 100 * USDC);
        L.setLedgerChargeCap(10);
        _submit(_h(_leaf(alice, 10, 0), 0)); // seq 1, active at once
        _setDelay(1 hours);
        uint64 s2 = _submit(_h(_leaf(alice, 20, 0), 0)); // seq 2, pending
        _submit(_h(_leaf(alice, 15, 0), 0)); // seq 3 undercuts seq 2: counts 0
        _expectSubmitRevert(_h(_leaf(alice, 26, 0), 0), "ledger: charge cap exceeded"); // 11 over seq 3
        EntitlementFacet(diamond).vetoEntitlementRootsThrough(s2 + 1);
        _expectSubmitRevert(_h(_leaf(alice, 41, 0), 0), "ledger: charge cap exceeded"); // 31 over seq 1
        _submit(_h(_leaf(alice, 40, 0), 0)); // seq 4: 30 over active seq 1, 3 seqs
    }

    /// Booking moves money to revenue too, so the cap counts it, from the
    /// active root's booked total.
    function test_accept_chargeCapCountsBooking() public {
        _fund(alice, 100 * USDC);
        L.setLedgerChargeCap(10);
        _expectSubmitRevert(_h(_leaf(alice, 6, 0), 5), "ledger: charge cap exceeded");
        _submit(_h(_leaf(alice, 6, 0), 4)); // nothing free: books 0, x402Applied stays 0
        (,, uint256 applied,,) = L.ledgerTotals();
        assertEq(applied, 0);
        // From the active root's 4, not x402Applied's 0: the 4 counted when it was accepted.
        _expectSubmitRevert(_h(_leaf(alice, 6, 0), 15), "ledger: charge cap exceeded");
        _submit(_h(_leaf(alice, 6, 0), 14));
    }

    /// Booking an activation leaves for later is not counted again, so a
    /// carry above the cap never stops new roots (review 11-16 I3).
    function test_accept_bookingCarryNeverStallsTheCap() public {
        _fund(alice, 100 * USDC);
        L.setLedgerChargeCap(10);
        _setDelay(1 hours);
        _submit(_h(_none(), 10)); // seq 1: 10 <= 10 x 1
        vm.warp(_now() + 1);
        uint64 s2 = _submit(_h(_none(), 20)); // seq 2: 20 <= 10 x 2
        vm.warp(_now() + 1 hours);
        L.activateLedger(s2); // nothing free: books 0, carries 20
        (,, uint256 applied,,) = L.ledgerTotals();
        assertEq(applied, 0);
        usdc.mint(diamond, 20); // the x402 USDC arrives late
        vm.warp(_now() + 1);
        _expectSubmitRevert(_h(_none(), 31), "ledger: charge cap exceeded"); // new booking still capped
        uint64 s3 = _submit(_h(_none(), 20)); // no new booking
        vm.warp(_now() + 1 hours);
        L.activateLedger(s3);
        (,, applied,,) = L.ledgerTotals();
        assertEq(applied, 20, "the carry is booked once USDC is free");
    }

    /// 16 roots waiting with none activated fill the ring; a veto frees a
    /// slot, and so does an activation (everything below it).
    function test_accept_ringFullThenReuse() public {
        _setDelay(1 hours);
        for (uint256 i = 0; i < 16; i++) {
            _submit(_h(_none(), 0));
        }
        _expectSubmitRevert(_h(_none(), 0), "ledger: ring full");
        EntitlementFacet(diamond).vetoEntitlementRoots(1); // seq 1's epoch, and every root after it
        assertEq(_submit(_h(_none(), 0)), 17);
        (bool inRing,,,,) = L.ledgerRootState(1);
        assertFalse(inRing);
        assertEq(L.ledgerRoot(1).seq, 0, "an evicted root reads as zeros");
        assertEq(L.ledgerRoot(17).seq, 17);
        for (uint256 i = 18; i <= 32; i++) {
            assertEq(_submit(_h(_none(), 0)), i); // the vetoed slots are free
        }
        _expectSubmitRevert(_h(_none(), 0), "ledger: ring full");
        vm.warp(_now() + 1 hours);
        L.activateLedger(32);
        assertEq(_submit(_h(_none(), 0)), 33);
    }

    /// A veto never applies to the active root (review IF-2). Its slot may be
    /// reused: 16 roots wait above it, and its copy stays readable (review 11-16 I1).
    function test_accept_activeRootKeptWhenItsSlotIsReused() public {
        _setDelay(1 hours);
        _fund(alice, 100 * USDC);
        uint64 s = _submit(_h(_leaf(alice, 5, 0), 0));
        vm.warp(_now() + 1 hours);
        L.activateLedger(s);
        EntitlementFacet(diamond).vetoEntitlementRoots(1);
        EntitlementFacet(diamond).vetoEntitlementRootsThrough(1);
        (, bool vetoed,,,) = L.ledgerRootState(s);
        assertFalse(vetoed);
        for (uint256 i = 0; i < 16; i++) {
            _submit(_h(_leaf(alice, 5, 0), 0));
        }
        // Seq 17 took the active root's slot; seq 18 would take seq 2's, still waiting.
        _expectSubmitRevert(_h(_leaf(alice, 5, 0), 0), "ledger: ring full");
        assertEq(L.ledgerRoot(17).seq, 17);
        assertEq(_activeSeq(), s);
        assertEq(L.activeLedgerRoot().charged, 5);
        assertEq(L.ledgerRoot(s).seq, s);
        (bool inRing,,,,) = L.ledgerRootState(s);
        assertTrue(inRing);
        assertEq(L.ledgerBalance(alice, s, _proof(alice)), 100 * USDC - 5);
        vm.warp(_now() + 1 hours);
        L.activateLedger(17);
        assertEq(_submit(_h(_leaf(alice, 5, 0), 0)), 18);
    }

    /// A halt with 15 roots waiting above the active one: the next root takes
    /// the active root's slot, and the active root still pays (review 11-16 I1).
    function test_accept_haltWithAFullRingDoesNotBrick() public {
        _fund(alice, 100 * USDC);
        _request(alice, 10 * USDC);
        _setDelay(1 hours);
        vm.warp(_now() + 30 minutes);
        uint64 a = _submit(_h(_leaf(alice, 1, 0), 0)); // covers the request
        vm.warp(_now() + 1 hours);
        L.activateLedger(a);
        for (uint256 i = 0; i < 15; i++) {
            vm.warp(_now() + 1);
            _submit(_h(_leaf(alice, 1, 0), 0));
        }
        L.setLedgerGuardian(address(0x6A2D));
        vm.prank(address(0x6A2D));
        L.guardianHalt(); // vetoes seqs 2..16
        SettlementFacet(diamond).unpause();
        vm.warp(_now() + 10);
        uint64 s = _submit(_h(_leaf(alice, 2, 0), 0));
        assertEq(s, 17);
        assertEq(_activeSeq(), a);
        _h(_leaf(alice, 1, 0), 0); // root a's tree, for the proof
        vm.prank(alice);
        assertEq(L.executeWithdraw(a, _proof(alice)), 10 * USDC);
        vm.warp(_now() + 1 hours);
        L.activateLedger(s);
        assertEq(_activeSeq(), s);
    }

    // ── activate ─────────────────────────────────────────────────────────────

    function test_activate_delayZeroActivatesAtAccept() public {
        _fund(alice, 10 * USDC);
        vm.expectEmit(true, true, false, true, diamond);
        emit LedgerRootActivated(1, 1, 4 * USDC, 0, 0);
        uint64 s = _submit(_h(_leaf(alice, 4 * USDC, 0), 0));
        assertEq(_activeSeq(), s);
        assertEq(_liability(), 6 * USDC);
    }

    /// At delay 0 a root whose money checks fail stays pending: submitEpoch
    /// never reverts on money.
    function test_activate_delayZeroStuckRootStaysPending() public {
        _fund(alice, 10 * USDC);
        vm.expectEmit(true, true, false, true, diamond);
        emit LedgerRootActivationFailed(epoch + 1, 1, 4); // overdrawn in aggregate
        uint64 s = _submit(_h(_leaf(alice, 11 * USDC, 0), 0));
        assertEq(_activeSeq(), 0);
        (bool inRing,,,,) = L.ledgerRootState(s);
        assertTrue(inRing);
        vm.expectRevert("ledger: overdrawn in aggregate");
        L.activateLedger(s);
        _fund(alice, 1 * USDC);
        L.activateLedger(s);
        assertEq(_activeSeq(), s);
    }

    /// At delay 0 an epoch vetoed before it settled is still submitted; it
    /// stays pending and never activates (review 11-16 M7).
    function test_activate_delayZeroPreVetoedEpochStaysPending() public {
        EntitlementFacet(diamond).vetoEntitlementRoots(epoch + 1);
        vm.expectEmit(true, true, false, true, diamond);
        emit LedgerRootActivationFailed(epoch + 1, 1, 1);
        uint64 s = _submit(_h(_none(), 0));
        assertEq(_activeSeq(), 0);
        (bool inRing, bool vetoed,,,) = L.ledgerRootState(s);
        assertTrue(inRing && vetoed);
        vm.expectRevert("ledger: root vetoed");
        L.activateLedger(s);
        assertEq(_submit(_h(_none(), 0)), s + 1);
        assertEq(_activeSeq(), s + 1);
    }

    function test_activate_waitsForTheDelay() public {
        _setDelay(1 hours);
        uint256 t = _now();
        uint64 s = _submit(_h(_none(), 0));
        (bool inRing, bool vetoed, bool challengeable, bool activatable, uint256 at) = L.ledgerRootState(s);
        assertTrue(inRing && challengeable);
        assertFalse(vetoed || activatable);
        assertEq(at, t + 1 hours);
        vm.warp(t + 1 hours - 1);
        vm.expectRevert("ledger: activation delay not over");
        L.activateLedger(s);
        vm.warp(t + 1 hours);
        (,, challengeable, activatable,) = L.ledgerRootState(s);
        assertFalse(challengeable);
        assertTrue(activatable);
        vm.prank(address(0xBEEF)); // anyone
        L.activateLedger(s);
        assertEq(_activeSeq(), s);
        vm.expectRevert("ledger: root not newer than the active one");
        L.activateLedger(s);
        vm.expectRevert("ledger: no such root");
        L.activateLedger(s + 1);
        vm.expectRevert("ledger: no such root");
        L.activateLedger(0);
    }

    function test_activate_vetoedByEpochOrSequence() public {
        _setDelay(1 hours);
        uint64 s1 = _submit(_h(_none(), 0));
        EntitlementFacet(diamond).vetoEntitlementRootsThrough(s1);
        uint64 s2 = _submit(_h(_none(), 0));
        EntitlementFacet(diamond).vetoEntitlementRoots(2); // the newest: nothing newer goes with it
        uint64 s3 = _submit(_h(_none(), 0));
        vm.warp(_now() + 1 hours);
        (, bool vetoed,,,) = L.ledgerRootState(s1);
        assertTrue(vetoed);
        vm.expectRevert("ledger: root vetoed");
        L.activateLedger(s1);
        vm.expectRevert("ledger: root vetoed");
        L.activateLedger(s2);
        L.activateLedger(s3);
    }

    /// A veto through a sequence not settled yet is refused: one wrong number
    /// would veto every future root (review 11-16 I2).
    function test_vetoThrough_refusesASequenceNotSettledYet() public {
        _fund(alice, 100 * USDC);
        _setDelay(1 hours);
        uint64 a = _submit(_h(_leaf(alice, 1, 0), 0));
        vm.warp(_now() + 1 hours);
        L.activateLedger(a);
        vm.expectRevert("not settled yet");
        EntitlementFacet(diamond).vetoEntitlementRootsThrough(5000); // an epoch id, meant sequence 1
        uint64 s = _submit(_h(_leaf(alice, 2, 0), 0));
        EntitlementFacet(diamond).vetoEntitlementRootsThrough(s); // the latest is fine
        (, bool vetoed,,,) = L.ledgerRootState(s);
        assertTrue(vetoed);
        s = _submit(_h(_leaf(alice, 2, 0), 0));
        vm.warp(_now() + 1 hours);
        L.activateLedger(s);
        assertEq(_activeSeq(), s);
    }

    /// A stolen key's fake credit stops activation for 15 roots; the owner's
    /// veto of its epoch, which reaches every newer root, leaves the ledger
    /// working (review 11-16 I1, scenario B).
    function test_vetoOfAStuckRingDoesNotBrick() public {
        address mallory = address(0x9999);
        _fund(alice, 100 * USDC);
        _setDelay(1 hours);
        uint64 a = _submit(_h(_leaf(alice, 1, 0), 0));
        vm.warp(_now() + 1 hours);
        L.activateLedger(a);
        LedgerTestTree.Leaf[] memory bad = new LedgerTestTree.Leaf[](2);
        bad[0] = LedgerTestTree.Leaf(alice, 1, 0);
        bad[1] = LedgerTestTree.Leaf(mallory, 0, 1_000_000 * 1e6);
        vm.warp(_now() + 1);
        uint256 badEpoch = epoch + 1;
        _submit(_h(bad, 0)); // seq 2
        for (uint256 i = 0; i < 14; i++) {
            vm.warp(_now() + 1);
            bad[0].c = uint64(2 + i); // honest roots keep the floor (the credit)
            _submit(_h(bad, 0));
        }
        vm.warp(_now() + 2 hours);
        vm.expectRevert("ledger: credits exceed USDC nobody is owed");
        L.activateLedger(16);
        EntitlementFacet(diamond).vetoEntitlementRoots(badEpoch); // and seqs 3..16
        uint64 s = _submit(_h(_leaf(alice, 16, 0), 0));
        assertEq(s, 17);
        vm.warp(_now() + 1 hours);
        L.activateLedger(s);
        assertEq(_activeSeq(), s);
    }

    function test_activate_pausedRefuses() public {
        _setDelay(1 hours);
        uint64 s = _submit(_h(_none(), 0));
        vm.warp(_now() + 1 hours);
        SettlementFacet(diamond).pause();
        (,,, bool activatable,) = L.ledgerRootState(s);
        assertFalse(activatable);
        vm.expectRevert("paused");
        L.activateLedger(s);
    }

    function test_activate_totalsDecreasedAgainstANewerActive() public {
        _setDelay(1 hours);
        _fund(alice, 100 * USDC);
        uint64 s1 = _submit(_h(_leaf(alice, 50, 0), 0));
        uint64 s2 = _submit(_h(_leaf(alice, 30, 0), 0)); // accepted: nothing active yet
        vm.warp(_now() + 1 hours);
        L.activateLedger(s1);
        vm.expectRevert("ledger: totals decreased");
        L.activateLedger(s2);
    }

    /// Every soft fail is logged with its reason, so the watcher can alert (audit M2).
    function test_activate_softTotalsDecreasedIsLogged() public {
        _setDelay(1 hours);
        _fund(alice, 100 * USDC);
        uint64 s1 = _submit(_h(_leaf(alice, 50, 0), 0));
        uint64 s2 = _submit(_h(_leaf(alice, 30, 0), 0));
        EntitlementFacet(diamond).publishEntitlementRoots(epoch, _emptyRoots());
        vm.warp(_now() + 1 hours);
        L.activateLedger(s1);
        vm.expectEmit(true, true, false, true, diamond);
        emit LedgerRootActivationFailed(epoch, s2, 2);
        EntitlementFacet(diamond).activateEntitlementRoots(epoch, _emptyRoots());
        assertEq(_activeSeq(), s1);
    }

    function test_activate_softCreditsNotFreeIsLogged() public {
        usdc.mint(diamond, 5 * USDC);
        vm.expectEmit(true, true, false, true, diamond);
        emit LedgerRootActivationFailed(epoch + 1, 1, 3);
        _submit(_h(_leaf(alice, 0, 6 * USDC), 0));
        assertEq(_activeSeq(), 0);
    }

    /// An activation that passes logs no failure.
    function test_activate_successLogsNoFailure() public {
        _fund(alice, 10 * USDC);
        vm.recordLogs();
        _submit(_h(_leaf(alice, 4 * USDC, 0), 0));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i = 0; i < logs.length; i++) {
            assertTrue(logs[i].topics[0] != LedgerRootActivationFailed.selector, "no failure event");
        }
        assertEq(_activeSeq(), 1);
    }

    /// Booked x402 USDC takes only what is free; the rest waits.
    function test_activate_bookedClampsAndCarries() public {
        usdc.mint(diamond, 5 * USDC);
        vm.expectEmit(true, true, false, true, diamond);
        emit LedgerRootActivated(1, 1, 0, 0, 5 * USDC);
        _submit(_h(_none(), 8 * USDC));
        (,, uint256 applied,,) = L.ledgerTotals();
        assertEq(applied, 5 * USDC);
        usdc.mint(diamond, 3 * USDC);
        vm.expectEmit(true, true, false, true, diamond);
        emit LedgerRootActivated(2, 2, 0, 0, 3 * USDC);
        _submit(_h(_none(), 8 * USDC));
        (,, applied,,) = L.ledgerTotals();
        assertEq(applied, 8 * USDC);
        assertEq(RevenueFacet(diamond).periodCount(), 2);
        assertEq(usdc.balanceOf(diamond), TreasuryFacet(diamond).obligations(address(usdc)), "nothing free left");
    }

    /// Credits are backed by free USDC, or the root waits.
    function test_activate_creditsMustBeFree() public {
        _setDelay(1 hours);
        usdc.mint(diamond, 5 * USDC);
        uint64 s = _submit(_h(_leaf(alice, 0, 6 * USDC), 0));
        vm.warp(_now() + 1 hours);
        vm.expectRevert("ledger: credits exceed USDC nobody is owed");
        L.activateLedger(s);
        usdc.mint(diamond, 1 * USDC);
        L.activateLedger(s);
        assertEq(_liability(), 6 * USDC);
        assertEq(L.ledgerBalance(alice, s, _proof(alice)), 6 * USDC);
    }

    function test_activate_overdrawnInAggregate() public {
        _setDelay(1 hours);
        _fund(alice, 10 * USDC);
        uint64 s = _submit(_h(_leaf(alice, 10 * USDC + 1, 0), 0));
        vm.warp(_now() + 1 hours);
        vm.expectRevert("ledger: overdrawn in aggregate");
        L.activateLedger(s);
    }

    /// One period per activation: the charges since the active root plus the
    /// jobs resolved since, split 40/40/20; nothing moves at accept.
    function test_activate_splitsChargesAndFoldsJobs() public {
        _setDelay(1 hours);
        _fund(alice, 100 * USDC);
        JobFacet(diamond).setJobBasePrice(2 * USDC);
        usdc.mint(agent, 2 * USDC);
        OnChainData memory none;
        vm.startPrank(agent);
        usdc.approve(diamond, 2 * USDC);
        uint256 jobId = JobFacet(diamond).createJobAndPay(keccak256("WEATHER_CHECK"), none, address(0), 2 * USDC);
        vm.stopPrank();
        vm.prank(keeper);
        JobFacet(diamond).transitionToTerminal(jobId, keccak256("answer"), payoutA, hex"", 0, none);

        uint64 s = _submit(_h(_leaf(alice, 30 * USDC, 0), 0));
        (uint256 minerIn,,) = RevenueFacet(diamond).revenuePools();
        assertEq(minerIn, 0, "no money moves at accept");
        assertEq(RevenueFacet(diamond).pendingJobUSDC(), 2 * USDC);

        vm.warp(_now() + 1 hours);
        L.activateLedger(s);
        (uint256 m, uint256 ev, uint256 unclaimed) = RevenueFacet(diamond).revenuePools();
        assertEq(m, 12_800_000);
        assertEq(ev, 12_800_000);
        assertEq(unclaimed, 25_600_000);
        assertEq(TreasuryFacet(diamond).protocolFeesOwed(), 6_400_000);
        assertEq(RevenueFacet(diamond).pendingJobUSDC(), 0);
        assertEq(RevenueFacet(diamond).periodJobs(epoch).length, 1);
        (uint256 pe, uint256 pu,,) = RevenueFacet(diamond).periodAt(0);
        assertEq(pe, epoch);
        assertEq(pu, 32 * USDC);
        assertEq(SettlementFacet(diamond).epochNetUSDC(epoch), 30 * USDC);
        assertEq(_liability(), 70 * USDC);
        assertEq(usdc.balanceOf(diamond), TreasuryFacet(diamond).obligations(address(usdc)));
    }

    /// A root never activated is folded into the next one that is.
    function test_activate_supersededRootsFoldIntoOnePeriod() public {
        _setDelay(1 hours);
        _fund(alice, 100 * USDC);
        uint64 s1 = _submit(_h(_leaf(alice, 10 * USDC, 0), 0));
        vm.warp(_now() + 10 minutes);
        uint64 s2 = _submit(_h(_leaf(alice, 25 * USDC, 0), 0));
        vm.warp(_now() + 1 hours);
        L.activateLedger(s2);
        vm.expectRevert("ledger: root not newer than the active one");
        L.activateLedger(s1);
        assertEq(RevenueFacet(diamond).periodCount(), 1);
        (, uint256 pu,,) = RevenueFacet(diamond).periodAt(0);
        assertEq(pu, 25 * USDC);
    }

    /// activateEntitlementRoots activates the epoch's ledger root when due.
    function test_activate_viaEntitlementActivation() public {
        _setDelay(1 hours);
        _fund(alice, 100 * USDC);
        uint64 s = _submit(_h(_leaf(alice, 30 * USDC, 0), 0));
        EntitlementFacet(diamond).publishEntitlementRoots(epoch, _emptyRoots());
        vm.warp(_now() + 1 hours);
        EntitlementFacet(diamond).activateEntitlementRoots(epoch, _emptyRoots());
        assertEq(_activeSeq(), s);
        assertEq(_liability(), 70 * USDC);
    }

    /// A ledger root that cannot activate never blocks the entitlement roots (review IF-4).
    function test_activate_stuckRootDoesNotBlockEntitlements() public {
        _setDelay(1 hours);
        _fund(alice, 10 * USDC);
        uint64 s = _submit(_h(_leaf(alice, 11 * USDC, 0), 0));
        EntitlementFacet(diamond).publishEntitlementRoots(epoch, _emptyRoots());
        vm.warp(_now() + 1 hours);
        vm.expectEmit(true, true, false, true, diamond);
        emit LedgerRootActivationFailed(epoch, s, 4);
        EntitlementFacet(diamond).activateEntitlementRoots(epoch, _emptyRoots());
        assertEq(_activeSeq(), 0);
        vm.expectRevert("ledger: overdrawn in aggregate");
        L.activateLedger(s);
    }

    // ── Guardian ─────────────────────────────────────────────────────────────

    /// The guardian vetoes every pending root and pauses; only the owner unpauses.
    function test_guardianHalt() public {
        address g = address(0x6A2D);
        vm.prank(g);
        vm.expectRevert("ledger: not the guardian");
        L.guardianHalt();
        vm.prank(g);
        vm.expectRevert("not the owner");
        L.setLedgerGuardian(g);
        vm.expectEmit(false, false, false, true, diamond);
        emit LedgerGuardianSet(g);
        L.setLedgerGuardian(g);
        assertEq(L.ledgerGuardian(), g);

        _setDelay(1 hours);
        uint64 s1 = _submit(_h(_none(), 0));
        vm.warp(_now() + 1 hours);
        L.activateLedger(s1);
        uint64 s2 = _submit(_h(_none(), 0));
        uint64 s3 = _submit(_h(_none(), 0));
        vm.expectEmit(false, false, false, true, diamond);
        emit EntitlementRootsVetoedThrough(s3);
        vm.expectEmit(false, false, false, true, diamond);
        emit PausedSet(true);
        vm.prank(g);
        L.guardianHalt();
        assertTrue(SettlementFacet(diamond).paused());
        (, bool vetoed,,,) = L.ledgerRootState(s1);
        assertFalse(vetoed, "never the active root");
        (, vetoed,,,) = L.ledgerRootState(s2);
        assertTrue(vetoed);
        (, vetoed,,,) = L.ledgerRootState(s3);
        assertTrue(vetoed);
        vm.prank(g);
        vm.expectRevert("not the owner");
        SettlementFacet(diamond).unpause();

        SettlementFacet(diamond).unpause();
        uint64 s4 = _submit(_h(_none(), 0));
        vm.warp(_now() + 1 hours);
        L.activateLedger(s4);
        L.setLedgerGuardian(address(0));
        vm.prank(g);
        vm.expectRevert("ledger: not the guardian");
        L.guardianHalt();
        vm.expectRevert("ledger: not the guardian");
        L.guardianHalt(); // nor the owner
        assertFalse(SettlementFacet(diamond).paused());
    }

    // ── Limits ───────────────────────────────────────────────────────────────

    uint256 internal constant W = 7 days + 2 days + 30 minutes;

    function test_limits_strictAndLenient() public {
        L.setDefaultChargeLimit(50);
        assertEq(L.chargeLimitOf(alice), 50);
        // The default replaced "none" just now: challenges see none for a window.
        uint256 t = _now();
        assertEq(L.challengeLimitOf(alice), type(uint256).max);
        vm.warp(t + W - 1);
        assertEq(L.challengeLimitOf(alice), type(uint256).max);
        vm.warp(t + W);
        assertEq(L.challengeLimitOf(alice), 50);

        vm.prank(alice);
        L.setMyChargeLimit(10);
        t = _now();
        assertEq(L.chargeLimitOf(alice), 10);
        assertEq(L.challengeLimitOf(alice), 50, "alice's 0 meant the default, inside the window");
        vm.warp(t + W);
        assertEq(L.challengeLimitOf(alice), 10);

        vm.prank(alice);
        L.setMyChargeLimit(20);
        assertEq(L.challengeLimitOf(alice), 20);
        vm.warp(_now() + 1 days);
        vm.prank(alice);
        L.setMyChargeLimit(5);
        t = _now();
        assertEq(L.chargeLimitOf(alice), 5);
        assertEq(L.challengeLimitOf(alice), 20, "lowered: the old limit holds for the window");
        vm.warp(t + W - 1);
        assertEq(L.challengeLimitOf(alice), 20);
        vm.warp(t + W);
        assertEq(L.challengeLimitOf(alice), 5);
    }

    function test_limits_zeroMeansTheDefault() public {
        L.setDefaultChargeLimit(50);
        vm.warp(_now() + W);
        vm.prank(alice);
        L.setMyChargeLimit(10);
        vm.warp(_now() + W);
        vm.prank(alice);
        L.setMyChargeLimit(0);
        assertEq(L.chargeLimitOf(alice), 50);
        assertEq(L.challengeLimitOf(alice), 50);
        vm.warp(_now() + W);
        L.setDefaultChargeLimit(0); // none: higher than any limit, so at once
        assertEq(L.chargeLimitOf(alice), 0);
        assertEq(L.challengeLimitOf(alice), type(uint256).max);
    }

    function test_limits_defaultChange() public {
        L.setDefaultChargeLimit(50);
        vm.warp(_now() + W);
        L.setDefaultChargeLimit(30);
        uint256 t = _now();
        assertEq(L.chargeLimitOf(bob), 30);
        assertEq(L.challengeLimitOf(bob), 50);
        vm.prank(alice);
        L.setMyChargeLimit(25);
        assertEq(L.challengeLimitOf(alice), 50, "alice had the default inside the window");
        vm.warp(t + W);
        assertEq(L.challengeLimitOf(bob), 30);
    }

    /// GHSA-g3wf part 2: an agent may lower its limit, never raise it above the default.
    function test_limits_ownLimitNeverAboveTheDefault() public {
        L.setDefaultChargeLimit(50);
        vm.prank(alice);
        vm.expectRevert("ledger: limit above default");
        L.setMyChargeLimit(51);
        vm.prank(alice);
        L.setMyChargeLimit(50);
        assertEq(L.chargeLimitOf(alice), 50);
        vm.prank(alice);
        L.setMyChargeLimit(0);
        L.setDefaultChargeLimit(0); // no default: no ceiling
        vm.prank(alice);
        L.setMyChargeLimit(1000);
        assertEq(L.chargeLimitOf(alice), 1000);
    }

    function test_limits_reverts() public {
        vm.prank(alice);
        vm.expectRevert("ledger: amount too large");
        L.setMyChargeLimit(uint256(type(uint64).max) + 1);
        vm.prank(alice);
        vm.expectRevert("not the owner");
        L.setDefaultChargeLimit(1);
    }

    // ── Views and admin ──────────────────────────────────────────────────────

    function test_views() public {
        _fund(alice, 100 * USDC);
        LibLedger.Header memory h = _h(_leaf(alice, 30 * USDC, 5), 7);
        assertEq(
            L.ledgerHeaderHash(h),
            keccak256(
                abi.encode(
                    keccak256("TELEGRAPH_LEDGER_HEADER_V1"), h.tree, h.charged, h.credited, h.x402Booked, h.count, h.cutoff
                )
            )
        );
        assertEq(L.ledgerBalance(alice, 0, new LibLedger.LeafProof[](0)), 100 * USDC);
        usdc.mint(diamond, 12);
        uint64 s = _submit(h);
        LibLedger.Root memory r = L.ledgerRoot(s);
        assertEq(r.tree, h.tree);
        assertEq(r.charged, 30 * USDC);
        assertEq(r.credited, 5);
        assertEq(r.x402Booked, 7);
        assertEq(r.count, 1);
        assertEq(r.cutoff, h.cutoff);
        assertEq(r.acceptedAt, _now());
        assertEq(r.epochId, epoch);
        assertEq(r.seq, s);
        assertEq(L.activeLedgerRoot().tree, h.tree);
        assertEq(L.ledgerBalance(alice, s, _proof(alice)), 70 * USDC + 5);
        vm.expectRevert("ledger: no such root");
        L.ledgerBalance(alice, s + 1, _proof(alice));
        (uint256 d, uint256 w, uint256 applied, uint256 e, uint256 cap) = L.ledgerTotals();
        assertEq(d, 100 * USDC);
        assertEq(w + cap, 0);
        assertEq(applied, 7);
        assertEq(e, 70 * USDC + 5);
    }

    function test_setUSDCToken() public {
        vm.prank(alice);
        vm.expectRevert("not the owner");
        L.setUSDCToken(alice);
        vm.expectRevert("zero address");
        L.setUSDCToken(address(0));
        L.setUSDCToken(address(usdc)); // nothing owed yet
        _fund(alice, 1);
        vm.expectRevert("USDC owed: the token cannot change");
        L.setUSDCToken(address(0xD0D0));
    }

    /// A root accepted against an older active root never moves the cutoff
    /// back when it activates after a root with a later cutoff (review 11-16).
    function test_activate_cutoffNeverGoesBack() public {
        _setDelay(1 hours);
        vm.warp(_now() + 10 hours);
        LibLedger.Header memory h = _h(_none(), 0);
        uint64 first = _submit(h);
        h.cutoff = uint32(_now() - 1 hours);
        uint64 second = _submit(h); // fine at accept: the active root is older
        vm.warp(_now() + 1 hours);
        L.activateLedger(first);
        vm.expectRevert("ledger: totals decreased");
        L.activateLedger(second);
        assertEq(_activeSeq(), first);
    }

    /// Off the test chains the delay must fit 15 block spacings, or the 16-slot
    /// ring fills and accept refuses every block (review 11-16).
    function test_delayFitsTheRing() public {
        EntitlementFacet E = EntitlementFacet(diamond);
        SettlementFacet S = SettlementFacet(diamond);
        vm.chainId(1);
        vm.expectRevert("ledger: delay above 15 block spacings");
        E.setEntitlementActivationDelay(6 hours); // no spacing yet
        S.setMinBlockSpacing(4 hours);
        E.setEntitlementActivationDelay(60 hours); // 15 x 4 h
        vm.expectRevert("ledger: delay above 15 block spacings");
        E.setEntitlementActivationDelay(60 hours + 1);
        vm.expectRevert("ledger: delay above 15 block spacings");
        S.setMinBlockSpacing(4 hours - 1);
        vm.expectRevert("ledger: delay above 15 block spacings");
        S.setMinBlockSpacing(0);
        vm.chainId(31337);
        S.setMinBlockSpacing(0); // a test chain needs no spacing
    }
}
