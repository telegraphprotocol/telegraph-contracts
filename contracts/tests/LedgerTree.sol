// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../evm/libraries/LibLedger.sol";
import "../evm/libraries/LibLedgerProof.sol";

/// Reference Merkle-sum tree (SPEC §1.4), built level by level the way
/// pkg/ledger builds it, so tests can also build bad trees: any leaf-level
/// node, or a node whose sums lie (parents' sums wrap, so overflow is buildable).
library LedgerTree {
    struct Node {
        bytes32 h;
        uint64 c;
        uint64 r;
    }

    struct Leaf {
        address a;
        uint64 c;
        uint64 r;
    }

    /// Levels of the tree of `ls`, in the order given (sort them for an
    /// honest tree): L[0] is the padded leaf level, L[last] = [top]. Empty: no levels.
    function build(Leaf[] memory ls) internal pure returns (Node[][] memory) {
        uint256 n = ls.length;
        if (n == 0) return new Node[][](0);
        Node[] memory lv = new Node[](1 << LibLedgerProof.depth(n));
        for (uint256 i = 0; i < n; i++) {
            lv[i] = Node(LibLedgerProof.leafHash(ls[i].a, ls[i].c, ls[i].r), ls[i].c, ls[i].r);
        }
        return fromLeafLevel(lv);
    }

    /// Levels above a padded leaf level of 2^d >= 2 nodes.
    function fromLeafLevel(Node[] memory lv) internal pure returns (Node[][] memory L) {
        uint256 d = 0;
        while ((uint256(1) << d) < lv.length) d++;
        L = new Node[][](d + 1);
        L[0] = lv;
        rebuild(L, 0);
    }

    /// Recomputes every level above `k` from level `k`.
    function rebuild(Node[][] memory L, uint256 k) internal pure {
        for (uint256 m = k + 1; m < L.length; m++) {
            Node[] memory below = L[m - 1];
            Node[] memory lv = new Node[](below.length / 2);
            for (uint256 j = 0; j < lv.length; j++) {
                (Node memory x, Node memory y) = (below[2 * j], below[2 * j + 1]);
                unchecked {
                    lv[j] = Node(LibLedgerProof.nodeHash(x.h, x.c, x.r, y.h, y.c, y.r), x.c + y.c, x.r + y.r);
                }
            }
            L[m] = lv;
        }
    }

    function header(Node[][] memory L, uint256 count, uint256 booked, uint256 cutoff)
        internal
        pure
        returns (LibLedger.Header memory h)
    {
        if (L.length != 0) (h.tree, h.charged, h.credited) = (top(L).h, top(L).c, top(L).r);
        (h.count, h.x402Booked, h.cutoff) = (uint32(count), uint64(booked), uint32(cutoff));
    }

    function top(Node[][] memory L) internal pure returns (Node memory) {
        return L[L.length - 1][0];
    }

    /// The path from the node at (level, index) to the top, 48 bytes a level.
    function path(Node[][] memory L, uint256 level, uint256 index) internal pure returns (bytes memory p) {
        for (uint256 m = level; m + 1 < L.length; m++) {
            Node memory s = L[m][(index >> (m - level)) ^ 1];
            p = abi.encodePacked(p, s.h, s.c, s.r);
        }
    }

    /// The 97-byte preimage of the node at (level >= 1, index).
    function preimage(Node[][] memory L, uint256 level, uint256 index) internal pure returns (bytes memory) {
        (Node memory x, Node memory y) = (L[level - 1][2 * index], L[level - 1][2 * index + 1]);
        return abi.encodePacked(bytes1(0x01), x.h, x.c, x.r, y.h, y.c, y.r);
    }

    function leafPreimage(Leaf memory l) internal pure returns (bytes memory) {
        return abi.encodePacked(bytes1(0x00), l.a, l.c, l.r);
    }

    function proof(Node[][] memory L, Leaf[] memory ls, uint256 i) internal pure returns (LibLedger.LeafProof memory) {
        return LibLedger.LeafProof(uint32(i), ls[i].a, ls[i].c, ls[i].r, path(L, 0, i));
    }

    /// `who`'s proof list in a sorted tree: its leaf, an edge leaf, or two neighbours.
    function proofOf(Node[][] memory L, Leaf[] memory ls, address who)
        internal
        pure
        returns (LibLedger.LeafProof[] memory ps)
    {
        uint256 n = ls.length;
        if (n == 0) return ps;
        ps = new LibLedger.LeafProof[](1);
        for (uint256 i = 0; i < n; i++) {
            if (ls[i].a == who) {
                ps[0] = proof(L, ls, i);
                return ps;
            }
        }
        if (who < ls[0].a) {
            ps[0] = proof(L, ls, 0);
        } else if (who > ls[n - 1].a) {
            ps[0] = proof(L, ls, n - 1);
        } else {
            ps = new LibLedger.LeafProof[](2);
            for (uint256 i = 0; i + 1 < n; i++) {
                if (ls[i].a < who && who < ls[i + 1].a) (ps[0], ps[1]) = (proof(L, ls, i), proof(L, ls, i + 1));
            }
        }
    }

    /// `who`'s (charged, credited) in `ls`, or zeros.
    function find(Leaf[] memory ls, address who) internal pure returns (uint64, uint64) {
        for (uint256 i = 0; i < ls.length; i++) {
            if (ls[i].a == who) return (ls[i].c, ls[i].r);
        }
        return (0, 0);
    }
}

/// Holds one root (sequence 1) in its own LibLedger storage, to test the proof code alone.
contract LedgerRootHarness {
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

    function headerHash(LibLedger.Header calldata h) external pure returns (bytes32) {
        return LibLedger.headerHash(h);
    }
}
