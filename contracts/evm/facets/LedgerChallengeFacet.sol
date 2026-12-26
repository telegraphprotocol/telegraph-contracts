// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/LibLedger.sol";
import "../libraries/LibLedgerProof.sol";

/// @title LedgerChallengeFacet
/// @notice Fraud proofs against a pending ledger root (SPEC §9). Anyone may
/// send one while the root is challengeable (LibLedger.challengeable); no bond,
/// no reward. A valid one emits LedgerRootChallenged, then LibLedger.halt():
/// every pending root is vetoed and the diamond pauses. A wrong one reverts
/// "ledger: no violation". No check fires against a root built by the node's
/// rule (SPEC §8), so an honest root cannot be challenged.
contract LedgerChallengeFacet {
    event LedgerRootChallenged(
        uint256 indexed epochId, uint256 indexed seq, uint8 kind, address indexed account, address challenger
    );
    // Emitted by LibLedger.halt().
    event EntitlementRootsVetoedThrough(uint256 stateSequence);
    event PausedSet(bool paused);

    /// @notice Kind 1: `inRoot[0]`'s account was charged more than its
    /// lenient limit per root since `baseSeq`, the newest non-vetoed root
    /// below `seq` (0 with no `inBase` when no root below is live).
    function challengeLimit(
        uint64 seq,
        LibLedger.LeafProof[] calldata inRoot,
        uint64 baseSeq,
        LibLedger.LeafProof[] calldata inBase
    ) external {
        LibLedger.Root storage R = _pending(seq);
        require(inRoot.length == 1, "ledger: invalid proof");
        LibLedgerProof.verifyLeaf(R, inRoot[0]);
        address u = inRoot[0].account;
        uint256 base = _limitBase(seq, baseSeq, u, inBase);
        uint256 lim = LibLedger.lenientLimit(u);
        uint256 chg = inRoot[0].charged;
        require(lim != type(uint256).max && chg > base && chg - base > lim * (seq - baseSeq), "ledger: no violation");
        _halt(R, seq, LibLedger.KIND_LIMIT, u);
    }

    /// @notice Kind 2: the leaf charges more than the account's on-chain
    /// deposits and its credits leave after its withdrawals.
    function challengeOverdrawn(uint64 seq, LibLedger.LeafProof calldata leaf) external {
        LibLedger.Root storage R = _pending(seq);
        LibLedgerProof.verifyLeaf(R, leaf);
        LibLedger.Account storage a = LibLedger.layout().accounts[leaf.account];
        require(uint256(leaf.charged) + a.withdrawn > uint256(a.deposited) + leaf.credited, "ledger: no violation");
        _halt(R, seq, LibLedger.KIND_OVERDRAWN, leaf.account);
    }

    /// @notice Kind 3: the account's charged or credited in `seq` is below its
    /// leaf in `earlierSeq`, the active root or a non-vetoed root after it.
    function challengeDecrease(
        uint64 seq,
        LibLedger.LeafProof[] calldata inRoot,
        uint64 earlierSeq,
        LibLedger.LeafProof calldata inEarlier
    ) external {
        LibLedger.Root storage R = _pending(seq);
        LibLedger.Root storage Q = LibLedger.root(earlierSeq);
        // Below the active root isVetoed reads false even for a vetoed root, so those never qualify.
        require(
            Q.seq == earlierSeq && earlierSeq < seq && earlierSeq >= LibLedger.layout().activeSeq, "ledger: no such root"
        );
        require(!LibLedger.isVetoed(Q), "ledger: earlier root vetoed");
        LibLedgerProof.verifyLeaf(Q, inEarlier);
        address u = inEarlier.account;
        (uint64 c, uint64 r) = LibLedgerProof.resolve(R, u, inRoot);
        require(c < inEarlier.charged || r < inEarlier.credited, "ledger: no violation");
        _halt(R, seq, LibLedger.KIND_DECREASE, u);
    }

    /// @notice Kind 4: two neighbouring leaves out of order (or the same account twice).
    function challengeOrder(uint64 seq, LibLedger.LeafProof calldata a, LibLedger.LeafProof calldata b) external {
        LibLedger.Root storage R = _pending(seq);
        LibLedgerProof.verifyLeaf(R, a);
        LibLedgerProof.verifyLeaf(R, b);
        require(uint256(b.index) == uint256(a.index) + 1, "ledger: invalid proof");
        require(a.account >= b.account, "ledger: no violation");
        _halt(R, seq, LibLedger.KIND_ORDER, b.account);
    }

    /// @notice Kind 5: a node (h, c, r) at `index` of its level (the tree's
    /// depth less the path's steps). At the leaves: an empty hash among them
    /// (index < count), or not (0, 0, 0) in the padding. Above them: an empty
    /// hash, which no inner node has (each hashes its children).
    function challengeShape(uint64 seq, uint32 index, bytes32 h, uint64 c, uint64 r, bytes calldata path) external {
        LibLedger.Root storage R = _pending(seq);
        uint256 d = LibLedgerProof.depth(R.count);
        uint256 steps = path.length / LibLedgerProof.STEP;
        require(steps <= d, "ledger: invalid proof");
        _climbs(R, index, d - steps, h, c, r, path);
        require(
            steps < d
                ? (R.count != 0 && h == 0)
                : (index < R.count ? h == 0 : (h != 0 || c != 0 || r != 0)),
            "ledger: no violation"
        );
        _halt(R, seq, LibLedger.KIND_SHAPE, address(0));
    }

    /// @notice Kind 6: a node at `level` (0 = leaves) whose preimage (37-byte
    /// leaf, 97-byte node) sums to other than what its parent claims for it
    /// (at the top, the header's totals). Summed in uint256, so children
    /// adding past 2^64-1 are provable.
    function challengeSum(
        uint64 seq,
        uint32 index,
        uint8 level,
        bytes calldata preimage,
        uint64 claimedC,
        uint64 claimedR,
        bytes calldata path
    ) external {
        LibLedger.Root storage R = _pending(seq);
        _climbs(R, index, level, keccak256(preimage), claimedC, claimedR, path);
        // The domain tag is part of the format (LibLedgerProof: leaves 0x00, inner
        // nodes 0x01). A node committed with any other tag is not a legal tree node,
        // and the tag-specific proofs cannot run on it — so the malformed preimage
        // halts the root here instead of reverting (report 2026-12-23, Aghazie F1:
        // an unchallengeable root would otherwise activate and drain escrow).
        bool validFormat;
        uint256 c;
        uint256 r;
        if (level == 0) {
            validFormat = preimage.length == 37 && preimage[0] == 0x00;
            if (validFormat) {
                (c, r) = (uint64(bytes8(preimage[21:29])), uint64(bytes8(preimage[29:37])));
            }
        } else {
            validFormat = preimage.length == 97 && preimage[0] == 0x01;
            if (validFormat) {
                c = uint256(uint64(bytes8(preimage[33:41]))) + uint64(bytes8(preimage[81:89]));
                r = uint256(uint64(bytes8(preimage[41:49]))) + uint64(bytes8(preimage[89:97]));
            }
        }
        require(!validFormat || c != claimedC || r != claimedR, "ledger: no violation");
        _halt(R, seq, LibLedger.KIND_SUM, address(0));
    }

    function _pending(uint64 seq) private view returns (LibLedger.Root storage R) {
        R = LibLedger.root(seq);
        require(LibLedger.challengeable(R, seq), "ledger: root not challengeable");
    }

    /// `u`'s charge in the limit base `baseSeq` (SPEC §9.2 kind 1), after
    /// checking it is the newest non-vetoed root below `seq`.
    function _limitBase(uint64 seq, uint64 baseSeq, address u, LibLedger.LeafProof[] calldata inBase)
        private
        view
        returns (uint256 chg)
    {
        // Never below the active root (never vetoed, so always a candidate): the
        // loop below checks only the last RING-1 roots, which may all be vetoed.
        require(baseSeq < seq && baseSeq >= LibLedger.layout().activeSeq, "ledger: bad base root");
        if (baseSeq != 0) {
            LibLedger.Root storage B = LibLedger.root(baseSeq);
            require(B.seq == baseSeq && !LibLedger.isVetoed(B), "ledger: bad base root");
            (chg,) = LibLedgerProof.resolve(B, u, inBase);
        } else {
            require(inBase.length == 0, "ledger: bad base root");
        }
        // Every root between is vetoed. One no longer in the ring was: a root
        // newer than the active one leaves the ring only once vetoed.
        uint256 s = seq - baseSeq > LibLedger.RING ? seq - LibLedger.RING : baseSeq;
        for (++s; s < seq; ++s) {
            LibLedger.Root storage p = LibLedger.root(s);
            require(p.seq != s || LibLedger.isVetoed(p), "ledger: bad base root");
        }
    }

    /// Reverts unless the node (h, c, r) at `level`, position `index`, climbs `path` to R.
    function _climbs(
        LibLedger.Root storage R,
        uint256 index,
        uint256 level,
        bytes32 h,
        uint64 c,
        uint64 r,
        bytes calldata path
    ) private view {
        uint256 d = LibLedgerProof.depth(R.count);
        require(
            level <= d && index < (uint256(1) << (d - level)) && path.length == LibLedgerProof.STEP * (d - level),
            "ledger: invalid proof"
        );
        (bytes32 th, uint64 tc, uint64 tr) = LibLedgerProof.climb(h, c, r, index, path);
        require(th == R.tree && tc == R.charged && tr == R.credited, "ledger: invalid proof");
    }

    function _halt(LibLedger.Root storage R, uint64 seq, uint8 kind, address u) private {
        emit LedgerRootChallenged(R.epochId, seq, kind, u, msg.sender);
        LibLedger.halt();
    }
}
