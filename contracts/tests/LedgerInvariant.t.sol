// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./LedgerChallenge.t.sol";

/// Drives the ledger with a ghost honest node (SPEC §8 build rule, §14, §16.1).
/// The node serves asks and x402 payments off chain, builds each root by the
/// rule, and the handler checks every payout exactly and tries every challenge
/// on its roots. The first broken expectation is kept in `broken`.
contract LedgerHandler is Test {
    uint256 internal constant USDC = 1e6;
    uint256 internal constant DELAY = 1 hours; // set by the test
    uint256 internal constant FALLBACK = 7 days; // fallbackDelay() at that delay
    uint256 internal constant LAG = 30 minutes;
    uint256 internal constant MAX_STALE = 2 days;
    bytes32 internal constant NO_VIOLATION = keccak256("ledger: no violation");

    address internal immutable diamond;
    address internal immutable owner;
    address internal immutable keeper;
    SimpleERC20 internal immutable usdc;
    LedgerFacet internal immutable L;
    LedgerChallengeFacet internal immutable C;
    address[4] internal actors = [address(0x1000), address(0x2000), address(0x3000), address(0x4000)];

    uint256 internal epoch;
    mapping(address => uint64) public usage; // served, cumulative
    mapping(address => uint64) public credit; // x402 leftovers, cumulative
    uint64 public booked; // served x402, cumulative
    mapping(uint256 => LedgerTree.Leaf[]) internal leavesOf; // every root submitted, by seq
    mapping(uint256 => bool) public honest;
    // A vetoed root a newer one replaced in the ring: no view reads its veto any more.
    mapping(uint256 => bool) public evictedVetoed;
    uint256 public revenue; // Σ over activations of dChg + booked
    string public broken;
    mapping(string => uint256) public ran;
    uint256[4] internal last; // A.charged, A.credited, x402Applied, activeSeq (Σdep/Σwd rebase: GHSA-wvmv)

    constructor(address d, address token, address o, address k) {
        (diamond, usdc, owner, keeper) = (d, SimpleERC20(token), o, k);
        (L, C) = (LedgerFacet(d), LedgerChallengeFacet(d));
    }

    modifier step() {
        _;
        _monotonic();
    }

    // ── Actions ──────────────────────────────────────────────────────────────

    function deposit(uint256 who, uint256 amount) public step {
        address u = actors[who % 4];
        amount = bound(amount, 1, 100 * USDC);
        usdc.mint(u, amount);
        vm.startPrank(u);
        usdc.approve(diamond, amount);
        L.depositUSDC(amount);
        vm.stopPrank();
    }

    function ask(uint256 who, uint256 price) public step {
        _ask(actors[who % 4], bound(price, 1, 5 * USDC));
    }

    /// An x402 payment: the settle moved `paid` into the diamond; `served` is
    /// booked, the rest credited to the payer.
    function x402(uint256 who, uint256 paid, uint256 served) public step {
        paid = bound(paid, 1, 5 * USDC);
        served = bound(served, 0, paid);
        usdc.mint(diamond, paid);
        booked += uint64(served);
        credit[actors[who % 4]] += uint64(paid - served);
    }

    /// A root by the rule; every challenge on it must fail at once (H1).
    function submit() public step {
        uint256 seq = _honestSubmit();
        if (seq != 0) _tryAll(seq);
    }

    function warp(uint256 dt) public step {
        vm.warp(_now() + bound(dt, 1 minutes, 8 hours));
    }

    function activate(uint256 pick) public step {
        uint256[] memory p = _pending();
        if (p.length != 0) _activate(p[pick % p.length]);
    }

    function request(uint256 who, uint256 amount) public step {
        amount = bound(amount, 1, 300 * USDC);
        vm.prank(actors[who % 4]);
        L.requestWithdraw(amount);
    }

    function cancel(uint256 who) public step {
        address u = actors[who % 4];
        (,, uint256 q,) = L.ledgerAccount(u);
        if (q == 0) return;
        vm.prank(u);
        L.cancelWithdraw();
    }

    function execute(uint256 who) public step {
        _execute(actors[who % 4]);
    }

    function executeFallback(uint256 who) public step {
        _fallback(actors[who % 4]);
    }

    /// The agent's own limit (0 = the default); lowering it must not make an
    /// honest root challengeable (the lenient window).
    function setLimit(uint256 who, uint256 v) public step {
        v = bound(v, 0, 50 * USDC); // the default (setUp): an agent may not raise above it
        vm.prank(actors[who % 4]);
        L.setMyChargeLimit(v);
    }

    function pause() public step {
        vm.prank(owner);
        SettlementFacet(diamond).pause();
    }

    function unpause() public step {
        vm.prank(owner);
        SettlementFacet(diamond).unpause();
    }

    /// Every challenge, with valid proofs, on a challengeable honest root: each must say "no violation" (H1).
    function tryChallenges(uint256 pick) public step {
        uint256[] memory p = _pending();
        uint256 n;
        for (uint256 i = 0; i < p.length; i++) {
            (,, bool ch,,) = L.ledgerRootState(uint64(p[i]));
            if (ch && honest[p[i]]) p[n++] = p[i];
        }
        if (n != 0) _tryAll(p[pick % n]);
    }

    /// The whole cutoff path: request, the covering root, its activation, the claim.
    function claim(uint256 who, uint256 amount) public step {
        if (_paused()) return;
        address u = actors[who % 4];
        amount = bound(amount, 1, 300 * USDC);
        vm.prank(u);
        L.requestWithdraw(amount);
        vm.warp(_now() + LAG);
        uint256 seq = _honestSubmit();
        if (seq == 0) return;
        _tryAll(seq);
        vm.warp(_now() + DELAY);
        _activate(seq);
        _execute(u);
    }

    // ── v2 scenarios (SPEC §16.1) ────────────────────────────────────────────

    /// C-2: an ask, then a request before the epoch closes.
    function askThenRequest(uint256 who, uint256 price, uint256 amount) public step {
        address u = actors[who % 4];
        _ask(u, bound(price, 1, 5 * USDC));
        amount = bound(amount, 1, 300 * USDC);
        vm.prank(u);
        L.requestWithdraw(amount);
        ran["askThenRequest"]++;
    }

    /// C-1: the node dies with a root pending; past the fallback the user
    /// withdraws against it; then the pending root activates.
    function deadNode(uint256 who) public step {
        if (_paused()) return;
        address u = actors[who % 4];
        _ask(u, 5 * USDC);
        if (_honestSubmit() == 0) return;
        vm.prank(u);
        L.requestWithdraw(300 * USDC);
        vm.warp(_now() + FALLBACK);
        _fallback(u);
        uint256[] memory p = _pending();
        for (uint256 i = 0; i < p.length; i++) {
            _activate(p[i]);
        }
        ran["deadNode"]++;
    }

    /// I-1: the owner vetoes through the latest root, at or above the active one.
    function ownerVetoThrough() public step {
        uint256 s = _latest();
        vm.prank(owner);
        try EntitlementFacet(diamond).vetoEntitlementRootsThrough(s) {
            ran["ownerVetoThrough"]++;
        } catch {}
    }

    /// The owner vetoes a pending root by its epoch; every newer one goes with it.
    function ownerVetoPending(uint256 pick) public step {
        uint256[] memory p = _pending();
        if (p.length == 0) return;
        uint256 e = L.ledgerRoot(uint64(p[pick % p.length])).epochId;
        vm.prank(owner);
        EntitlementFacet(diamond).vetoEntitlementRoots(e);
    }

    /// I-2: a stolen key submits a provably bad root and challenges it itself
    /// (everything pending dies), then, once unpaused, a root over the limit:
    /// kind 1 against the newest non-vetoed root below must still catch it.
    function selfChallenge(uint256 who) public step {
        if (_paused()) return;
        address u = actors[who % 4];
        (uint256 dep, uint256 wd,,) = L.ledgerAccount(u);
        LedgerTree.Leaf[] memory ls = _withCharge(_build(), u, _sat(dep + credit[u], wd) + 1);
        uint256 bad = _submitLeaves(ls, keeper);
        if (bad == 0) return;
        LedgerTree.Leaf[] memory st = leavesOf[bad];
        try C.challengeOverdrawn(uint64(bad), LedgerTree.proofOf(LedgerTree.build(st), st, u)[0]) {}
        catch {
            _fail("I-2: an overdrawn root was not challenged");
            return;
        }
        vm.prank(owner);
        SettlementFacet(diamond).unpause();

        uint256 lim = L.challengeLimitOf(u);
        if (lim == type(uint256).max) return;
        uint256 s = _latest() + 1;
        uint256 base = _newestLiveBelow(s);
        (uint64 bc,) = _leaf(base, u);
        uint256 over = bc + lim * (s - base) + 1;
        if (over > type(uint64).max) return;
        ls = _withCharge(_build(), u, over);
        if (_submitLeaves(ls, keeper) != s) return;
        st = leavesOf[s];
        LibLedger.LeafProof[] memory inR = LedgerTree.proofOf(LedgerTree.build(st), st, u);
        LedgerTree.Leaf[] memory bl = leavesOf[base];
        try C.challengeLimit(uint64(s), inR, uint64(base), LedgerTree.proofOf(LedgerTree.build(bl), bl, u)) {}
        catch {
            _fail("I-2: an over-limit root was not challenged");
            return;
        }
        vm.prank(owner);
        SettlementFacet(diamond).unpause();
        ran["selfChallenge"]++;
    }

    /// I-8: the settlement key submits a root lowering a leaf of the newest pending root
    /// to its active value; the node builds on it; the owner vetoes it, and
    /// with it the node's root. The node's next root must be unchallengeable.
    function ownerLowersLeaf(uint256 who) public step {
        if (_paused()) return;
        uint256[] memory p = _pending();
        if (p.length == 0) return;
        uint256 P = p[p.length - 1];
        address u;
        uint64 ac;
        for (uint256 i = 0; i < 4 && u == address(0); i++) {
            address x = actors[(who % 4 + i) % 4];
            (uint64 pc,) = _leaf(P, x);
            (ac,) = _leaf(_active().seq, x);
            if (pc > ac) u = x;
        }
        if (u == address(0)) return;
        uint256 q = _submitLeaves(_withCharge(leavesOf[P], u, ac), keeper);
        if (q == 0) return;
        uint256 r = _honestSubmit();
        uint256 e = L.ledgerRoot(uint64(q)).epochId;
        vm.prank(owner);
        EntitlementFacet(diamond).vetoEntitlementRoots(e);
        if (r != 0 && !_vetoed(r)) _fail("a root built on a vetoed one stayed live");
        r = _honestSubmit();
        if (r == 0) return;
        _tryAll(r);
        ran["ownerLowersLeaf"]++;
    }

    // ── The end of a run (L1) ────────────────────────────────────────────────

    /// The node dies: everyone asks for everything and, past the fallback,
    /// gets exactly min(request, balance less pending charges, E); then the
    /// pending roots still activate.
    function finish() external {
        for (uint256 i = 0; i < 4; i++) {
            vm.prank(actors[i]);
            L.requestWithdraw(1e9 * USDC);
        }
        vm.warp(_now() + FALLBACK);
        for (uint256 i = 0; i < 4; i++) {
            _fallback(actors[i]);
        }
        vm.prank(owner);
        SettlementFacet(diamond).unpause();
        uint256[] memory p = _pending();
        for (uint256 i = 0; i < p.length; i++) {
            _activate(p[i]);
        }
        _monotonic();
    }

    // ── The node ─────────────────────────────────────────────────────────────

    /// KnockGate: the balance less unbilled usage and the request covers the
    /// price, and the usage since the limit base stays within the limit.
    function _ask(address u, uint256 price) internal {
        (uint256 dep, uint256 wd, uint256 q,) = L.ledgerAccount(u);
        if (dep + credit[u] < wd + usage[u] + price + q) return;
        uint256 lim = L.chargeLimitOf(u);
        (uint64 bc,) = _leaf(_newestLiveBelow(_latest() + 1), u);
        if (lim != 0 && usage[u] + price > bc + lim) return;
        usage[u] += uint64(price);
    }

    /// SPEC §8 for every actor: max(floor, min(usage, leaf_B + strictLimit, room)).
    function _build() internal view returns (LedgerTree.Leaf[] memory ls) {
        uint256[] memory lv = _lives();
        uint256 B = lv.length == 0 ? 0 : lv[lv.length - 1];
        ls = new LedgerTree.Leaf[](4);
        uint256 n;
        for (uint256 i = 0; i < 4; i++) {
            address u = actors[i];
            (uint256 dep, uint256 wd, uint256 q, uint256 at) = L.ledgerAccount(u);
            uint64 floor_;
            bool covered;
            for (uint256 k = 0; k < lv.length; k++) {
                (uint64 c,) = _leaf(lv[k], u);
                if (c > floor_) floor_ = c;
                if (q != 0 && L.ledgerRoot(uint64(lv[k])).cutoff >= at + LAG) covered = true;
            }
            uint256 room = _sat(dep + credit[u], wd);
            // The first covering root charges the usage before the request (C-2).
            bool skip = q == 0 || (!covered && _now() + MAX_STALE + DELAY < at + FALLBACK);
            if (!skip) room = _sat(room, q);
            uint256 top = usage[u];
            uint256 lim = L.chargeLimitOf(u);
            (uint64 bc,) = _leaf(B, u);
            if (lim != 0 && bc + lim < top) top = bc + lim;
            if (room < top) top = room;
            if (top < floor_) top = floor_;
            if (top != 0 || credit[u] != 0) ls[n++] = LedgerTree.Leaf(u, uint64(top), credit[u]);
        }
        assembly {
            mstore(ls, n)
        }
    }

    function _honestSubmit() internal returns (uint256 seq) {
        if (_paused()) return 0;
        LedgerTree.Leaf[] memory ls = _build();
        uint256 s = _latest() + 1;
        if (!_slotFree(s)) return 0;
        // The node scales a root down to the cap; these runs stay under it, else skip.
        LibLedger.Root memory A = _active();
        (,,,, uint256 cap) = L.ledgerTotals();
        uint256 chg;
        for (uint256 i = 0; i < ls.length; i++) {
            chg += ls[i].c;
        }
        if (cap != 0 && _sat(chg, A.charged) + booked - A.x402Booked > cap * (s - A.seq)) return 0;
        seq = _submitLeaves(ls, keeper);
        if (seq == 0) {
            _fail("an honest root was refused");
            return 0;
        }
        honest[seq] = true;
        ran["submit"]++;
    }

    /// Submits the sorted tree of `ls` from `from`; 0 if refused.
    function _submitLeaves(LedgerTree.Leaf[] memory ls, address from) internal returns (uint256) {
        uint256 s = _latest() + 1;
        if (!_slotFree(s)) return 0;
        LibLedger.Header memory h = LedgerTree.header(LedgerTree.build(ls), ls.length, booked, _now());
        LibEntitlement.Roots memory none;
        LibLedger.Root memory A = _active();
        (,,,, uint256 cap) = L.ledgerTotals();
        epoch++;
        bytes32 psr = LibEntitlement.protocolStateRoot(none);
        bool evicts = s > LibLedger.RING && _vetoed(s - LibLedger.RING);
        vm.prank(from);
        try SettlementFacet(diamond).submitEpoch(epoch, psr, hex"", 0, 0, h) {
            if (evicts) evictedVetoed[s - LibLedger.RING] = true;
            delete leavesOf[s];
            for (uint256 i = 0; i < ls.length; i++) {
                leavesOf[s].push(ls[i]);
            }
            // I10: what accept let through is within the cap.
            if (cap != 0 && h.charged - A.charged + h.x402Booked - A.x402Booked > cap * (s - A.seq)) _fail("I10");
            return s;
        } catch {
            epoch--;
            return 0;
        }
    }

    function _activate(uint256 seq) internal {
        LibLedger.Root memory R = L.ledgerRoot(uint64(seq));
        if (_paused() || seq <= _active().seq || _vetoed(seq) || _now() < R.acceptedAt + DELAY) return;
        LibLedger.Root memory A = _active();
        (,, uint256 applied,,) = L.ledgerTotals();
        try L.activateLedger(uint64(seq)) {
            (,, uint256 after_,,) = L.ledgerTotals();
            revenue += (R.charged - A.charged) + (after_ - applied);
            ran["activate"]++;
        } catch {
            if (honest[seq]) _fail("an honest root did not activate");
        }
    }

    // ── Users ────────────────────────────────────────────────────────────────

    /// The cutoff path pays exactly min(request, balance under A, E) (I4).
    function _execute(address u) internal {
        (uint256 dep, uint256 wd, uint256 q, uint256 at) = L.ledgerAccount(u);
        LibLedger.Root memory A = _active();
        if (q == 0 || A.seq == 0 || A.cutoff < at + LAG) return;
        (uint64 c, uint64 r) = _leaf(A.seq, u);
        uint256 exp = _min(q, _min(_sat(dep + r, c + wd), _E()));
        _pay(u, exp, abi.encodeCall(L.executeWithdraw, (A.seq, _proofIn(A.seq, u))));
    }

    /// The fallback pays exactly min(request, deposits + active credits − the
    /// highest charge in A and every pending root − withdrawals, E) (I4).
    function _fallback(address u) internal {
        (uint256 dep, uint256 wd, uint256 q, uint256 at) = L.ledgerAccount(u);
        if (q == 0 || _now() < at + FALLBACK) return;
        uint256 a = _active().seq;
        uint256[] memory p = _pending();
        LibLedger.LeafProof[][] memory ps = new LibLedger.LeafProof[][](1 + p.length);
        (uint64 maxc, uint64 cred) = _leaf(a, u);
        if (a != 0) ps[0] = _proofIn(a, u);
        for (uint256 i = 0; i < p.length; i++) {
            ps[i + 1] = _proofIn(p[i], u);
            (uint64 c,) = _leaf(p[i], u);
            if (c > maxc) maxc = c;
        }
        uint256 exp = _min(q, _min(_sat(dep + cred, uint256(maxc) + wd), _E()));
        _pay(u, exp, abi.encodeCall(L.executeWithdrawFallback, (uint64(a), ps)));
    }

    function _pay(address u, uint256 exp, bytes memory data) internal {
        uint256 held = usdc.balanceOf(u);
        vm.prank(u);
        (bool ok, bytes memory ret) = diamond.call(data);
        if (exp == 0) {
            if (ok) _fail("paid with nothing to withdraw");
            return;
        }
        if (!ok) return _fail("a withdrawal reverted");
        if (abi.decode(ret, (uint256)) != exp || usdc.balanceOf(u) != held + exp) _fail("I4: wrong payout");
        ran[bytes4(data) == L.executeWithdraw.selector ? "paid" : "fallbackPaid"]++;
    }

    // ── H1 ───────────────────────────────────────────────────────────────────

    function _tryAll(uint256 seq) internal {
        LedgerTree.Leaf[] memory ls = leavesOf[seq];
        LedgerTree.Node[][] memory T = LedgerTree.build(ls);
        uint64 s = uint64(seq);
        uint256 base = _newestLiveBelow(seq);
        LedgerTree.Leaf[] memory bl = leavesOf[base];
        LedgerTree.Node[][] memory BT = LedgerTree.build(bl);
        for (uint256 i = 0; i < ls.length; i++) {
            LibLedger.LeafProof[] memory one = new LibLedger.LeafProof[](1);
            one[0] = LedgerTree.proof(T, ls, i);
            try C.challengeLimit(s, one, uint64(base), LedgerTree.proofOf(BT, bl, ls[i].a)) {
                _fail("H1: kind 1");
            } catch Error(string memory why) {
                _expectNoViolation(1, why);
            } catch {
                _fail("H1 attempt kind 1 panicked");
            }
            try C.challengeOverdrawn(s, one[0]) {
                _fail("H1: kind 2");
            } catch Error(string memory why) {
                _expectNoViolation(2, why);
            } catch {
                _fail("H1 attempt kind 2 panicked");
            }
            if (i + 1 < ls.length) {
                try C.challengeOrder(s, one[0], LedgerTree.proof(T, ls, i + 1)) {
                    _fail("H1: kind 4");
                } catch Error(string memory why) {
                    _expectNoViolation(4, why);
                } catch {
                    _fail("H1 attempt kind 4 panicked");
                }
            }
            bytes memory pre = LedgerTree.leafPreimage(ls[i]);
            try C.challengeSum(s, uint32(i), 0, pre, ls[i].c, ls[i].r, LedgerTree.path(T, 0, i)) {
                _fail("H1: kind 6");
            } catch Error(string memory why) {
                _expectNoViolation(6, why);
            } catch {
                _fail("H1 attempt kind 6 panicked");
            }
        }
        uint256[] memory lv = _lives();
        for (uint256 k = 0; k < lv.length && lv[k] < seq; k++) {
            LedgerTree.Leaf[] memory ql = leavesOf[lv[k]];
            LedgerTree.Node[][] memory QT = LedgerTree.build(ql);
            for (uint256 j = 0; j < ql.length; j++) {
                LibLedger.LeafProof[] memory inR = LedgerTree.proofOf(T, ls, ql[j].a);
                try C.challengeDecrease(s, inR, uint64(lv[k]), LedgerTree.proof(QT, ql, j)) {
                    _fail("H1: kind 3");
                } catch Error(string memory why) {
                    _expectNoViolation(3, why);
                } catch {
                    _fail("H1 attempt kind 3 panicked");
                }
            }
        }
        if (T.length == 0) return;
        for (uint256 i = 0; i < T[0].length; i++) {
            LedgerTree.Node memory x = T[0][i];
            try C.challengeShape(s, uint32(i), x.h, x.c, x.r, LedgerTree.path(T, 0, i)) {
                _fail("H1: kind 5");
            } catch Error(string memory why) {
                _expectNoViolation(5, why);
            } catch {
                _fail("H1 attempt kind 5 panicked");
            }
        }
        for (uint256 k = 1; k < T.length; k++) {
            for (uint256 i = 0; i < T[k].length; i++) {
                LedgerTree.Node memory x = T[k][i];
                bytes memory pre = LedgerTree.preimage(T, k, i);
                try C.challengeSum(s, uint32(i), uint8(k), pre, x.c, x.r, LedgerTree.path(T, k, i)) {
                    _fail("H1: kind 6");
                } catch Error(string memory why) {
                    _expectNoViolation(6, why);
                } catch {
                    _fail("H1 attempt kind 6 panicked");
                }
            }
        }
        ran["tryAll"]++;
    }

    function _expectNoViolation(uint256 kind, string memory why) internal {
        if (keccak256(bytes(why)) != NO_VIOLATION) {
            _fail(string.concat("H1 attempt kind ", vm.toString(kind), " was malformed: ", why));
        }
    }

    // ── Reading the chain ────────────────────────────────────────────────────

    function _now() internal view returns (uint256) {
        return vm.getBlockTimestamp();
    }

    function _latest() internal view returns (uint256) {
        return SettlementFacet(diamond).stateSequence();
    }

    function _active() internal view returns (LibLedger.Root memory) {
        return L.activeLedgerRoot();
    }

    function _paused() internal view returns (bool) {
        return SettlementFacet(diamond).paused();
    }

    function _E() internal view returns (uint256 e) {
        (,,, e,) = L.ledgerTotals();
    }

    function _vetoed(uint256 s) internal view returns (bool v) {
        (, v,,,) = L.ledgerRootState(uint64(s));
    }

    /// The active root and every non-vetoed root after it in the ring, oldest first.
    function _lives() internal view returns (uint256[] memory out) {
        uint256 latest = _latest();
        uint256 lo = _active().seq;
        if (lo == 0) lo = 1;
        out = new uint256[](latest + 1 > lo ? latest + 1 - lo : 0);
        uint256 n;
        for (uint256 s = lo; s <= latest; s++) {
            if (L.ledgerRoot(uint64(s)).seq == s && !_vetoed(s)) out[n++] = s;
        }
        assembly {
            mstore(out, n)
        }
    }

    function _pending() internal view returns (uint256[] memory p) {
        p = _lives();
        uint256 a = _active().seq;
        uint256 n;
        for (uint256 i = 0; i < p.length; i++) {
            if (p[i] > a) p[n++] = p[i];
        }
        assembly {
            mstore(p, n)
        }
    }

    /// The newest live root below `seq`, 0 if none (the kind 1 base).
    function _newestLiveBelow(uint256 seq) internal view returns (uint256 b) {
        uint256[] memory lv = _lives();
        for (uint256 i = 0; i < lv.length && lv[i] < seq; i++) {
            b = lv[i];
        }
    }

    /// The ring slot `seq` would take is free: never used, the active root or older, or vetoed.
    function _slotFree(uint256 seq) internal view returns (bool) {
        if (seq <= LibLedger.RING) return true;
        uint256 old = seq - LibLedger.RING;
        return old <= _active().seq || _vetoed(old);
    }

    function _leaf(uint256 s, address u) internal view returns (uint64, uint64) {
        if (s == 0) return (0, 0);
        return LedgerTree.find(leavesOf[s], u);
    }

    function _proofIn(uint256 s, address u) internal view returns (LibLedger.LeafProof[] memory) {
        LedgerTree.Leaf[] memory ls = leavesOf[s];
        return LedgerTree.proofOf(LedgerTree.build(ls), ls, u);
    }

    /// `ls` with `u`'s charge set to `c` (inserted in order if absent; dropped if it ends empty).
    function _withCharge(LedgerTree.Leaf[] memory ls, address u, uint256 c)
        internal
        pure
        returns (LedgerTree.Leaf[] memory out)
    {
        out = new LedgerTree.Leaf[](ls.length + 1);
        uint256 n;
        bool done;
        for (uint256 i = 0; i <= ls.length; i++) {
            if (!done && (i == ls.length || ls[i].a >= u)) {
                done = true;
                uint64 r = i < ls.length && ls[i].a == u ? ls[i].r : 0;
                if (c != 0 || r != 0) out[n++] = LedgerTree.Leaf(u, uint64(c), r);
                if (i < ls.length && ls[i].a == u) continue;
            }
            if (i < ls.length) out[n++] = ls[i];
        }
        assembly {
            mstore(out, n)
        }
    }

    // ── Checks ───────────────────────────────────────────────────────────────

    /// I5: these never fall.
    function _monotonic() internal {
        LibLedger.Root memory A = _active();
        (,, uint256 applied,,) = L.ledgerTotals();
        uint256[4] memory now_ = [uint256(A.charged), A.credited, applied, A.seq];
        for (uint256 i = 0; i < 4; i++) {
            if (now_[i] < last[i]) _fail(string.concat("I5: value ", vm.toString(i), " fell"));
        }
        last = now_;
    }

    function _fail(string memory why) internal {
        if (bytes(broken).length == 0) broken = why;
    }

    function _sat(uint256 a, uint256 b) internal pure returns (uint256) {
        return a > b ? a - b : 0;
    }

    function _min(uint256 a, uint256 b) internal pure returns (uint256) {
        return a < b ? a : b;
    }
}

/// The accounting invariants (SPEC §14) over random runs of the handler, the
/// v2 scenarios as fixed runs, and a garbage leaf that activates (I-5).
contract LedgerInvariantTest is LedgerChallengeBase {
    LedgerHandler internal handler;

    function setUp() public override {
        super.setUp();
        L.setDefaultChargeLimit(50 * USDC);
        L.setLedgerChargeCap(1000 * USDC);
        vm.warp(_now() + WINDOW); // so "none" no longer counts for the default
        handler = new LedgerHandler(diamond, address(usdc), owner, keeper);
        targetContract(address(handler));
        bytes4[] memory s = new bytes4[](22);
        s[0] = LedgerHandler.deposit.selector;
        s[1] = LedgerHandler.ask.selector;
        s[2] = LedgerHandler.x402.selector;
        s[3] = LedgerHandler.submit.selector;
        s[4] = LedgerHandler.warp.selector;
        s[5] = LedgerHandler.activate.selector;
        s[6] = LedgerHandler.request.selector;
        s[7] = LedgerHandler.cancel.selector;
        s[8] = LedgerHandler.execute.selector;
        s[9] = LedgerHandler.executeFallback.selector;
        s[10] = LedgerHandler.setLimit.selector;
        s[11] = LedgerHandler.pause.selector;
        s[12] = LedgerHandler.unpause.selector;
        s[13] = LedgerHandler.tryChallenges.selector;
        s[14] = LedgerHandler.askThenRequest.selector;
        s[15] = LedgerHandler.deadNode.selector;
        s[16] = LedgerHandler.ownerVetoThrough.selector;
        s[17] = LedgerHandler.ownerVetoPending.selector;
        s[18] = LedgerHandler.selfChallenge.selector;
        s[19] = LedgerHandler.ownerLowersLeaf.selector;
        s[20] = LedgerHandler.submit.selector; // roots twice as often
        s[21] = LedgerHandler.claim.selector;
        targetSelector(FuzzSelector(address(handler), s));
    }

    /// I1, I2, I5–I8, I10, I11 and H1 after every call.
    /// forge-config: default.invariant.runs = 256
    /// forge-config: default.invariant.depth = 64
    /// forge-config: default.invariant.fail-on-revert = true
    function invariant_ledger() public view {
        _checkAll();
    }

    /// L1: the node dies; everyone is paid exactly by the fallback; the pending roots still activate.
    function afterInvariant() public {
        handler.finish();
        _checkAll();
    }

    function _checkAll() internal view {
        assertEq(handler.broken(), "", "handler");
        // I1 solvency
        assertGe(usdc.balanceOf(diamond), TreasuryFacet(diamond).obligations(address(usdc)), "I1");
        // I2: E >= 0 (escrowLiability is checked math: it would revert)
        LibLedger.Root memory A = L.activeLedgerRoot();
        (uint256 dep, uint256 wd, uint256 applied, uint256 e,) = L.ledgerTotals();
        assertEq(dep + A.credited, wd + A.charged + e, "I2");
        // I7
        assertLe(applied, A.x402Booked, "I7");
        // I8 ring, I11 finality
        uint256 latest = SettlementFacet(diamond).stateSequence();
        for (uint256 s = A.seq; s <= latest && s != 0; s++) {
            // The active root and every live root after it; a vetoed one may be reused.
            if (s == A.seq || !(_vetoed(uint64(s)) || handler.evictedVetoed(s))) {
                assertEq(L.ledgerRoot(uint64(s)).seq, s, "I8");
            }
        }
        if (A.seq != 0) assertFalse(_vetoed(A.seq), "I11");
        // I6: every period is one activation's charges and booking (no jobs here)
        uint256 total;
        uint256 n = RevenueFacet(diamond).periodCount();
        for (uint256 i = 0; i < n; i++) {
            (, uint256 usdc_,,) = RevenueFacet(diamond).periodAt(i);
            total += usdc_;
        }
        assertEq(total, handler.revenue(), "I6");
        (uint256 minerIn, uint256 evaluatorIn,) = RevenueFacet(diamond).revenuePools();
        assertLe(minerIn + evaluatorIn, total, "I6 split");
    }

    /// Each v2 scenario, run once on purpose (the random runs may skip some).
    function test_scenarios() public {
        for (uint256 i = 0; i < 4; i++) {
            handler.deposit(i, 100 * USDC);
            handler.ask(i, 5 * USDC);
            handler.x402(i, 3 * USDC, 1 * USDC);
        }
        handler.submit();
        handler.warp(1 hours);
        handler.activate(0);
        // C-2: ask, request before the close; the covering root charges the ask.
        handler.askThenRequest(0, 5 * USDC, 300 * USDC);
        handler.warp(30 minutes);
        handler.submit();
        handler.tryChallenges(0);
        handler.warp(1 hours);
        handler.activate(0);
        handler.execute(0);
        (uint256 d, uint256 w,,) = L.ledgerAccount(address(0x1000));
        assertEq(w, d + 2 * USDC - 10 * USDC, "paid the balance less both asks");
        // I-8, then C-1, I-1, I-2.
        handler.ask(1, 5 * USDC);
        handler.submit();
        handler.ownerLowersLeaf(1);
        handler.deadNode(2);
        handler.ask(3, 5 * USDC);
        handler.submit();
        handler.ownerVetoThrough();
        handler.selfChallenge(3);
        handler.ask(3, 5 * USDC);
        handler.submit();
        handler.tryChallenges(0);
        assertEq(handler.broken(), "");
        assertGt(handler.ran("askThenRequest"), 0);
        assertGt(handler.ran("ownerLowersLeaf"), 0);
        assertGt(handler.ran("deadNode"), 0);
        assertGt(handler.ran("ownerVetoThrough"), 0);
        assertGt(handler.ran("selfChallenge"), 0);
        assertGt(handler.ran("tryAll"), 1);
        afterInvariant();
    }

    /// I-5: a leaf nobody can open, within the cap, activates; then everyone
    /// withdraws. Payouts clamp to E, so the loss stays with escrow users
    /// (the last one out) and miners' USDC and I1 are untouched.
    function test_garbageLeafThenEveryoneWithdraws() public {
        address[3] memory us = [alice, bob, carol];
        LedgerTree.Leaf[] memory ls = new LedgerTree.Leaf[](3);
        for (uint256 i = 0; i < 3; i++) {
            _fund(us[i], 100 * USDC);
            ls[i] = _l(us[i], 10 * USDC, 0);
            vm.prank(us[i]);
            L.requestWithdraw(100 * USDC);
        }
        vm.warp(_now() + 30 minutes);
        LedgerTree.Node[] memory lv = new LedgerTree.Node[](4);
        for (uint256 i = 0; i < 3; i++) {
            lv[i] = LedgerTree.Node(LibLedgerProof.leafHash(ls[i].a, ls[i].c, ls[i].r), ls[i].c, ls[i].r);
        }
        lv[3] = LedgerTree.Node(keccak256("no preimage"), uint64(50 * USDC), 0); // the garbage leaf
        T memory g = _rootOf(lv, 4);
        g.ls = ls;
        // Nothing provable: the shape is fine, every real leaf is honest.
        _shapeAndSumsHold(g);
        vm.expectRevert("ledger: no violation");
        C.challengeShape(g.seq, 3, lv[3].h, lv[3].c, 0, LedgerTree.path(g.L, 0, 3));
        _activate(g);
        (,,, uint256 e,) = L.ledgerTotals();
        assertEq(e, 300 * USDC - 80 * USDC, "E lost the garbage charge");
        uint256 obligations = TreasuryFacet(diamond).obligations(address(usdc)) - e;

        uint256 paid;
        for (uint256 i = 0; i < 3; i++) {
            if (i == 2) {
                vm.expectEmit(true, false, false, true, diamond);
                emit LedgerFacet.WithdrawShortPaid(us[i], 90 * USDC, 40 * USDC); // the last one out
            }
            vm.prank(us[i]);
            paid += L.executeWithdraw(g.seq, LedgerTree.proofOf(g.L, ls, us[i]));
        }
        assertEq(paid, 220 * USDC, "90 + 90 + the 40 left");
        assertEq(usdc.balanceOf(carol), 40 * USDC, "the last one out takes the loss");
        (,,, e,) = L.ledgerTotals();
        assertEq(e, 0);
        assertEq(TreasuryFacet(diamond).obligations(address(usdc)), obligations, "miners' USDC untouched");
        assertGe(usdc.balanceOf(diamond), obligations, "I1");
    }
}
