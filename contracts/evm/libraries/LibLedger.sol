// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibEntitlement.sol";
import "./LibParams.sol";
import "./LibPause.sol";

/// @title LibLedger
/// @notice Escrow as one Merkle-sum root per epoch (docs/design/ledger-root.md).
/// The chain keeps per user only what the user does on chain (deposited,
/// withdrawn, one open request); the node's charges and x402 credits are
/// cumulative leaves (account, charged, credited) under a root that submitEpoch
/// carries. Money moves when a root activates (LibLedgerOps), after the
/// entitlement activation delay, unless vetoed.
///
/// Own diamond storage slot. Append-only once deployed: no embedded struct, no
/// fixed array, so every type here may grow at its end.
library LibLedger {
    bytes32 internal constant POSITION = keccak256("telegraph.ledger.v1");
    bytes32 internal constant HEADER_TAG = keccak256("TELEGRAPH_LEDGER_HEADER_V1");
    uint256 internal constant RING = 16;
    /// ring[ACTIVE] keeps a copy of the active root once its own slot is
    /// reused, so 16 roots can wait above it (review 11-16 I1).
    uint256 internal constant ACTIVE = RING;
    /// A root unlocks a request only if its cutoff is this far past it: longer
    /// than the node's view lag, so the node stopped spending the request by then.
    uint256 internal constant REQUEST_LAG = 30 minutes;
    /// The oldest cutoff a root may carry when accepted.
    uint256 internal constant MAX_STALE = 2 days;
    /// How long a replaced charge limit still counts for challenges: the
    /// longest activation delay (7 days) + MAX_STALE + REQUEST_LAG.
    uint256 internal constant LENIENT_WINDOW = 7 days + MAX_STALE + REQUEST_LAG;
    uint8 internal constant KIND_LIMIT = 1;
    uint8 internal constant KIND_OVERDRAWN = 2;
    uint8 internal constant KIND_DECREASE = 3;
    uint8 internal constant KIND_ORDER = 4;
    uint8 internal constant KIND_SHAPE = 5;
    uint8 internal constant KIND_SUM = 6;

    /// What submitEpoch carries; its hash is in the signed epoch block hash.
    struct Header {
        bytes32 tree;
        uint64 charged;
        uint64 credited;
        uint64 x402Booked; // cumulative served x402 USDC
        uint32 count;
        uint32 cutoff; // every charge, credit and request before it is in this tree
    }

    /// An accepted root. 3 slots; in a mapping, so fields may be appended.
    struct Root {
        bytes32 tree;
        uint64 charged;
        uint64 credited;
        uint64 x402Booked;
        uint32 count;
        uint32 cutoff;
        uint40 acceptedAt;
        uint40 epochId;
        uint64 seq; // stateSequence at accept; 0 = empty slot
    }

    /// What the user did on chain. 1 slot. Fields are only ever written one
    /// at a time, so facets built before bondNonce keep it.
    struct Account {
        uint64 deposited;
        uint64 withdrawn;
        uint64 requested;
        uint32 requestedAt;
        uint32 bondNonce; // EscrowBondFacet: bonds paid from escrow so far
    }

    /// A charge limit and what it replaced inside LENIENT_WINDOW. 1 slot.
    struct Limit {
        uint64 current;
        uint64 lenient; // the max of the values replaced inside the window
        uint40 until; // the window's end
        bool sawZero; // a 0 was in force inside the window
    }

    struct LeafProof {
        uint32 index;
        address account;
        uint64 charged;
        uint64 credited;
        bytes path; // depth x 48 bytes, leaf level first: hash ‖ charged ‖ credited
    }

    struct Layout {
        uint64 totalDeposited;
        uint64 totalWithdrawn;
        uint64 x402Applied; // x402Booked already moved to revenue
        uint64 activeSeq; // 0 = no root ever activated
        uint64 chargeCap; // per root since the newest non-vetoed one; 0 = none (test chains)
        address guardian; // may halt (guardianHalt); 0 = none
        mapping(uint256 => Root) ring; // key = seq % RING; key ACTIVE: see root()
        mapping(address => Account) accounts;
        mapping(address => Limit) limits; // address(0) = the default
    }

    // Same signatures as LedgerFacet's, EntitlementFacet's and SettlementFacet's,
    // so the logs are identical.
    event Deposited(address indexed user, uint256 amount);
    event EntitlementRootsVetoed(uint256 indexed epochId);
    event EntitlementRootsVetoedThrough(uint256 stateSequence);
    event PausedSet(bool paused);

    function layout() internal pure returns (Layout storage l) {
        bytes32 position = POSITION;
        assembly {
            l.slot := position
        }
    }

    function headerHash(Header calldata h) internal pure returns (bytes32) {
        return keccak256(abi.encode(HEADER_TAG, h.tree, h.charged, h.credited, h.x402Booked, h.count, h.cutoff));
    }

    /// Root `seq`: its ring slot, or the active root's copy once that slot was
    /// reused (LibLedgerOps.accept); callers check `.seq == seq`.
    function root(uint256 seq) internal view returns (Root storage r) {
        Layout storage l = layout();
        r = l.ring[seq % RING];
        if (r.seq != seq && seq == l.activeSeq) r = l.ring[ACTIVE];
    }

    /// Copies the active root `r` to ring[ACTIVE] before its slot is reused.
    /// Raw slots: a packed struct copy costs ~800 bytes of LibLedgerOps.
    /// Root is 3 slots; copy any slot appended to it too.
    function keepActive(Root storage r) internal {
        Root storage k = layout().ring[ACTIVE];
        assembly ("memory-safe") {
            let f := r.slot
            let t := k.slot
            sstore(t, sload(f))
            sstore(add(t, 1), sload(add(f, 1)))
            sstore(add(t, 2), sload(add(f, 2)))
        }
    }

    /// The active root, or an all-zero root (`any` false) when none ever
    /// activated (ring[ACTIVE] is only written once one has).
    function activeRoot() internal view returns (Root storage r, bool any) {
        uint256 s = layout().activeSeq;
        any = s != 0;
        r = root(s);
    }

    function delay() internal view returns (uint256) {
        return LibEntitlement.delay(LibEntitlement.layout());
    }

    /// A root waits `delay_` and blocks come at least `spacing` apart, so at
    /// most delay_ / spacing + 1 wait at once: delay_ <= 15 x spacing keeps the
    /// ring from filling on time alone, but roots the watcher has not approved
    /// can still fill all 16 slots (accept then refuses every block). Test
    /// chains (no spacing there) are exempt.
    function requireRingFits(uint256 delay_, uint256 spacing) internal view {
        require(
            delay_ <= (RING - 1) * spacing || block.chainid == 31337 || block.chainid == 11155111
                || block.chainid == 84532,
            "ledger: delay above 15 block spacings"
        );
    }

    /// The owner's (or a challenge's) veto of the root's epoch, by id or by
    /// sequence. Never true of the active root or older: a veto cannot undo
    /// an activation.
    function isVetoed(Root storage r) internal view returns (bool) {
        LibEntitlement.Layout storage e = LibEntitlement.layout();
        return r.seq > layout().activeSeq && (e.vetoed[r.epochId] || r.seq <= e.vetoedThroughSequence);
    }

    /// In the ring, newer than the active root, inside its delay and not vetoed.
    function challengeable(Root storage r, uint256 seq) internal view returns (bool) {
        return seq != 0 && r.seq == seq && seq > layout().activeSeq && block.timestamp < uint256(r.acceptedAt) + delay()
            && !isVetoed(r);
    }

    /// The limit the node uses: the agent's own, else the default. 0 = none.
    function strictLimit(address a) internal view returns (uint256) {
        Layout storage l = layout();
        uint256 own = l.limits[a].current;
        return own != 0 ? own : l.limits[address(0)].current;
    }

    /// The limit challenges use: the highest in force for `a` inside the last
    /// LENIENT_WINDOW. An agent's 0 means the default; the default's 0 means
    /// none. type(uint256).max = none.
    function lenientLimit(address a) internal view returns (uint256) {
        Layout storage l = layout();
        (uint256 own, bool ownZero) = _inWindow(l.limits[a]);
        if (!ownZero) return own;
        (uint256 def, bool defZero) = _inWindow(l.limits[address(0)]);
        if (defZero) return type(uint256).max;
        return own > def ? own : def;
    }

    function _inWindow(Limit storage x) private view returns (uint256 max, bool zero) {
        max = x.current;
        zero = max == 0;
        if (_held(x)) {
            if (x.lenient > max) max = x.lenient;
            zero = zero || x.sawZero;
        }
    }

    /// The replaced value counts inside the window and after it until the active
    /// root covers the change: else a stall turns the next honest root challengeable (GHSA-225c).
    function _held(Limit storage x) private view returns (bool) {
        if (block.timestamp < x.until) return true;
        if (x.until == 0) return false;
        (Root storage r, bool any) = activeRoot();
        // Before the first activation, the window alone: else a limit set at deploy leaves the first roots unbounded.
        return any && uint256(r.cutoff) < uint256(x.until) - LENIENT_WINDOW + REQUEST_LAG;
    }

    /// Sets `key`'s limit (address(0): the default), keeping the replaced
    /// value for LENIENT_WINDOW (SPEC §8).
    function setLimit(address key, uint256 v) internal {
        require(v <= type(uint64).max, "ledger: amount too large");
        Limit storage x = layout().limits[key];
        uint64 old = x.current;
        if (_held(x)) {
            if (old > x.lenient) x.lenient = old;
            if (old == 0) x.sawZero = true;
        } else {
            x.lenient = old;
            x.sawZero = old == 0;
        }
        x.until = uint40(block.timestamp + LENIENT_WINDOW);
        x.current = uint64(v);
    }

    /// Adds `amount` to `b`'s deposits: a deposit, or a job refund (no transfer).
    function deposit(address b, uint256 amount) internal {
        Layout storage l = layout();
        // Readers use only the difference: rebasing caps what escrow holds, not lifetime flow (GHSA-wvmv).
        uint64 m = l.totalWithdrawn < l.totalDeposited ? l.totalWithdrawn : l.totalDeposited;
        (l.totalDeposited, l.totalWithdrawn) = (l.totalDeposited - m, l.totalWithdrawn - m);
        require(uint256(l.totalDeposited) + amount <= type(uint64).max, "ledger: amount too large");
        l.totalDeposited += uint64(amount);
        l.accounts[b].deposited += uint64(amount);
        emit Deposited(b, amount);
    }

    /// USDC the diamond owes depositors under the active root:
    /// Σdeposited − Σwithdrawn + A.credited − A.charged. Checked; it cannot
    /// underflow: activation requires it non-negative and payouts clamp to it.
    function escrowLiability() internal view returns (uint256) {
        Layout storage l = layout();
        (Root storage a,) = activeRoot();
        return uint256(l.totalDeposited) + a.credited - l.totalWithdrawn - a.charged;
    }

    /// When a request opens whatever the roots say: max(withdrawFallback,
    /// delay + MAX_STALE + REQUEST_LAG + 1 day), so it never opens while a root
    /// built before the node saw the request can still be challenged.
    function fallbackDelay() internal view returns (uint256) {
        uint256 f = LibParams.get().withdrawFallback;
        uint256 g = delay() + MAX_STALE + REQUEST_LAG + 1 days;
        return f > g ? f : g;
    }

    /// A root built on a vetoed root is invalid too: once pending root `seq` is
    /// vetoed, so is every root after it in the ring (by its epoch). Roots
    /// accepted later build on the roots still live.
    function vetoNewer(uint256 seq) internal {
        if (seq <= layout().activeSeq || root(seq).seq != seq) return;
        LibEntitlement.Layout storage e = LibEntitlement.layout();
        uint256 latest = DiamondStorage.getStorage().stateSequence;
        for (uint256 s = seq + 1; s <= latest; s++) {
            uint256 id = root(s).epochId;
            if (!e.vetoed[id]) {
                e.vetoed[id] = true;
                emit EntitlementRootsVetoed(id);
            }
        }
    }

    /// Vetoes every pending root (never the active one) and pauses: a
    /// successful challenge, or the guardian on missing data. Honest roots are
    /// cumulative, so the next one supersedes everything vetoed.
    function halt() internal {
        uint256 seq = DiamondStorage.getStorage().stateSequence;
        LibEntitlement.Layout storage e = LibEntitlement.layout();
        if (seq > e.vetoedThroughSequence) e.vetoedThroughSequence = seq;
        LibPause.layout().paused = true;
        emit EntitlementRootsVetoedThrough(seq);
        emit PausedSet(true);
    }
}
