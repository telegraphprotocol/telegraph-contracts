// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "./LedgerTree.sol";

/// LibLedgerProof against the reference builder (SPEC §16.1): random sorted
/// trees of 0–40 leaves; every leaf proves, a mutated proof fails, a
/// non-member proves only zeros, and the index and path-length bounds hold.
contract LedgerProofFuzzTest is Test {
    LedgerRootHarness internal h = new LedgerRootHarness();

    /// `n` sorted accounts with gaps (sometimes the extreme 0x…01 and 0xff…ff),
    /// sums small enough that 40 leaves never overflow; some leaves credit only.
    function _tree(uint256 seed, uint256 n) internal returns (LedgerTree.Leaf[] memory ls, LedgerTree.Node[][] memory L) {
        ls = new LedgerTree.Leaf[](n);
        uint256 step = (uint256(1) << 160) / 64;
        for (uint256 i = 0; i < n; i++) {
            uint256 x = uint256(keccak256(abi.encode(seed, i)));
            uint256 a = step * (i + 1) + x % (step / 2);
            if (i == 0 && seed & 1 != 0) a = 1;
            if (i == n - 1 && seed & 2 != 0) a = type(uint160).max;
            uint64 c = x % 5 == 0 ? 0 : uint64(x >> 64) % (1 << 40);
            uint64 r = uint64(x >> 128) % (1 << 40);
            if (c == 0 && r == 0) r = 1;
            ls[i] = LedgerTree.Leaf(address(uint160(a)), c, r);
        }
        L = LedgerTree.build(ls);
        LibLedger.Header memory hd = LedgerTree.header(L, n, 0, 0);
        h.setRoot(hd.tree, hd.charged, hd.credited, uint32(n));
    }

    function _list(LibLedger.LeafProof memory p) internal pure returns (LibLedger.LeafProof[] memory ps) {
        ps = new LibLedger.LeafProof[](1);
        ps[0] = p;
    }

    function testFuzz_everyLeafProves(uint256 seed, uint256 n) public {
        n = bound(n, 1, 40);
        (LedgerTree.Leaf[] memory ls, LedgerTree.Node[][] memory L) = _tree(seed, n);
        for (uint256 i = 0; i < n; i++) {
            (uint64 c, uint64 r) = h.resolve(ls[i].a, _list(LedgerTree.proof(L, ls, i)));
            assertEq(c, ls[i].c);
            assertEq(r, ls[i].r);
        }
    }

    function testFuzz_aMutatedProofFails(uint256 seed, uint256 n, uint256 pick, uint256 how, uint256 at) public {
        n = bound(n, 1, 40);
        (LedgerTree.Leaf[] memory ls, LedgerTree.Node[][] memory L) = _tree(seed, n);
        LibLedger.LeafProof memory p = LedgerTree.proof(L, ls, pick % n);
        how %= 7;
        if (how == 0) p.charged ^= uint64(1) << (at % 64);
        else if (how == 1) p.credited ^= uint64(1) << (at % 64);
        else if (how == 2) p.account = address(uint160(p.account) ^ uint160(1) << (at % 160));
        else if (how == 3) p.index ^= uint32(1) << (at % 32);
        else if (how == 4) p.path[at % p.path.length] ^= bytes1(uint8(1) << (at % 8));
        else if (how == 5) p.path = bytes.concat(p.path, bytes1(0));
        else p.path = LedgerTree.path(L, 1, (pick % n) >> 1); // one level short
        vm.expectRevert("ledger: invalid proof");
        h.resolve(p.account, _list(p));
    }

    function testFuzz_nonMembersProveOnlyZeros(uint256 seed, uint256 n, address who) public {
        n = bound(n, 0, 40);
        (LedgerTree.Leaf[] memory ls, LedgerTree.Node[][] memory L) = _tree(seed, n);
        for (uint256 i = 0; i < n; i++) {
            vm.assume(ls[i].a != who);
        }
        (uint64 c, uint64 r) = h.resolve(who, LedgerTree.proofOf(L, ls, who));
        assertEq(c, 0);
        assertEq(r, 0);
        if (n == 0) return;
        // No member's own leaf says anything about `who` unless it is an edge or a neighbour of it.
        for (uint256 i = 0; i < n; i++) {
            bool edge = (i == 0 && who < ls[0].a) || (i == n - 1 && who > ls[n - 1].a);
            if (edge) continue;
            vm.expectRevert("ledger: invalid proof");
            h.resolve(who, _list(LedgerTree.proof(L, ls, i)));
        }
        // Two leaves that are not the neighbours around `who`.
        if (n >= 3) {
            LibLedger.LeafProof[] memory ps = new LibLedger.LeafProof[](2);
            uint256 i = seed % (n - 1);
            (ps[0], ps[1]) = (LedgerTree.proof(L, ls, i), LedgerTree.proof(L, ls, i + 1));
            if (!(ls[i].a < who && who < ls[i + 1].a)) {
                vm.expectRevert("ledger: invalid proof");
                h.resolve(who, ps);
            }
            ps[1] = LedgerTree.proof(L, ls, (i + 2) % n); // not adjacent
            vm.expectRevert("ledger: invalid proof");
            h.resolve(who, ps);
        }
    }

    /// The index must be a real position and the path exactly depth × 48 bytes.
    function testFuzz_indexAndPathBounds(uint256 seed, uint256 n, uint32 index) public {
        n = bound(n, 1, 40);
        (LedgerTree.Leaf[] memory ls, LedgerTree.Node[][] memory L) = _tree(seed, n);
        uint256 i = index % n;
        LibLedger.LeafProof memory p = LedgerTree.proof(L, ls, i);
        h.verify(p);
        // An index past count with the same low bits climbs the same way: still refused.
        uint256 alias_ = i + (uint256(1) << LibLedgerProof.depth(n));
        if (alias_ <= type(uint32).max) {
            p.index = uint32(alias_);
            vm.expectRevert("ledger: invalid proof");
            h.verify(p);
        }
        p.index = uint32(bound(index, n, type(uint32).max));
        vm.expectRevert("ledger: invalid proof");
        h.verify(p);
    }

    /// Positions in the padding (index >= count) never prove, even with a valid climb.
    function test_paddingNeverProves() public {
        (LedgerTree.Leaf[] memory ls, LedgerTree.Node[][] memory L) = _tree(7, 3);
        ls;
        LibLedger.LeafProof memory p = LibLedger.LeafProof(3, address(0), 0, 0, LedgerTree.path(L, 0, 3));
        vm.expectRevert("ledger: invalid proof");
        h.verify(p);
    }
}
