// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./LibLedger.sol";

/// @title LibLedgerProof
/// @notice Hashing and positional proofs of the ledger's Merkle-sum tree
/// (SPEC §1.3–1.5). Must match pkg/ledger byte for byte
/// (pkg/ledger/testvectors/ledger_vectors.json).
///
/// Leaves are sorted by account and padded to 2^depth with empty positions
/// (hash 0, sums 0). A node carries its subtree's sums, so the top commits to
/// the header's totals. Proofs are positional (not sorted-pair) so two leaves
/// can be proven neighbours: non-membership and the order challenge need it.
library LibLedgerProof {
    uint256 internal constant STEP = 48; // a path entry: hash(32) ‖ charged(8) ‖ credited(8)

    function leafHash(address a, uint64 c, uint64 r) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(bytes1(0x00), a, c, r));
    }

    function nodeHash(bytes32 lh, uint64 lc, uint64 lr, bytes32 rh, uint64 rc, uint64 rr)
        internal
        pure
        returns (bytes32)
    {
        return keccak256(abi.encodePacked(bytes1(0x01), lh, lc, lr, rh, rc, rr));
    }

    /// max(1, ceil(log2 count)), for count >= 1.
    function depth(uint256 count) internal pure returns (uint256 d) {
        d = 1;
        while ((uint256(1) << d) < count) d++;
    }

    /// Climbs `path` from a node at position `index` of its level; returns the top.
    function climb(bytes32 h, uint64 c, uint64 r, uint256 index, bytes calldata path)
        internal
        pure
        returns (bytes32, uint64, uint64)
    {
        for (uint256 k = 0; k + STEP <= path.length; k += STEP) {
            bytes32 sh = bytes32(path[k:k + 32]);
            uint64 sc = uint64(bytes8(path[k + 32:k + 40]));
            uint64 sr = uint64(bytes8(path[k + 40:k + 48]));
            h = index & 1 == 0 ? nodeHash(h, c, r, sh, sc, sr) : nodeHash(sh, sc, sr, h, c, r);
            c += sc;
            r += sr;
            index >>= 1;
        }
        return (h, c, r);
    }

    /// Reverts unless `p` is a real leaf (index < count) of `R`.
    function verifyLeaf(LibLedger.Root storage R, LibLedger.LeafProof calldata p) internal view {
        uint256 count = R.count;
        require(p.index < count && p.path.length == STEP * depth(count), "ledger: invalid proof");
        (bytes32 h, uint64 c, uint64 r) =
            climb(leafHash(p.account, p.charged, p.credited), p.charged, p.credited, p.index, p.path);
        require(h == R.tree && c == R.charged && r == R.credited, "ledger: invalid proof");
    }

    /// `who`'s (charged, credited) in `R` (SPEC §1.5): its own leaf, or zeros
    /// proven by an edge leaf or two neighbours. An empty tree takes no proof.
    function resolve(LibLedger.Root storage R, address who, LibLedger.LeafProof[] calldata ps)
        internal
        view
        returns (uint64 charged, uint64 credited)
    {
        uint256 count = R.count;
        if (count == 0 && ps.length == 0) return (0, 0);
        if (ps.length == 1) {
            LibLedger.LeafProof calldata p = ps[0];
            verifyLeaf(R, p);
            if (p.account == who) return (p.charged, p.credited);
            require(
                (p.index == 0 && who < p.account) || (p.index == count - 1 && who > p.account), "ledger: invalid proof"
            );
            return (0, 0);
        }
        require(ps.length == 2, "ledger: invalid proof");
        verifyLeaf(R, ps[0]);
        verifyLeaf(R, ps[1]);
        require(
            uint256(ps[1].index) == uint256(ps[0].index) + 1 && ps[0].account < who && who < ps[1].account,
            "ledger: invalid proof"
        );
        return (0, 0);
    }
}
