// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "./LedgerTree.sol";
import "../evm/libraries/LibEpochChain.sol";

/// pkg/ledger's Go vectors (TASKS §1.2) against the contracts and the
/// reference builder: hashes, the header in the block hash, trees, proofs and
/// non-members must match byte for byte.
contract LedgerVectorsTest is Test {
    string internal json;
    LedgerRootHarness internal h;

    function setUp() public {
        json = vm.readFile("../pkg/ledger/testvectors/ledger_vectors.json");
        h = new LedgerRootHarness();
    }

    function _has(string memory key) internal view returns (bool) {
        return vm.keyExistsJson(json, key);
    }

    function _u64(string memory key) internal view returns (uint64) {
        return uint64(vm.parseUint(vm.parseJsonString(json, key)));
    }

    function _i(string memory p, uint256 i) internal pure returns (string memory) {
        return string.concat(p, "[", vm.toString(i), "]");
    }

    function _header(string memory p) internal view returns (LibLedger.Header memory hd) {
        hd.tree = vm.parseJsonBytes32(json, string.concat(p, ".tree"));
        hd.charged = _u64(string.concat(p, ".charged"));
        hd.credited = _u64(string.concat(p, ".credited"));
        hd.x402Booked = _u64(string.concat(p, ".x402Booked"));
        hd.count = uint32(vm.parseJsonUint(json, string.concat(p, ".count")));
        hd.cutoff = uint32(vm.parseJsonUint(json, string.concat(p, ".cutoff")));
    }

    function _proof(string memory p) internal view returns (LibLedger.LeafProof memory q) {
        q.index = uint32(vm.parseJsonUint(json, string.concat(p, ".index")));
        q.account = vm.parseJsonAddress(json, string.concat(p, ".account"));
        q.charged = _u64(string.concat(p, ".charged"));
        q.credited = _u64(string.concat(p, ".credited"));
        q.path = vm.parseJsonBytes(json, string.concat(p, ".path"));
    }

    function _proofs(string memory p) internal view returns (LibLedger.LeafProof[] memory ps) {
        uint256 n;
        while (_has(_i(p, n))) n++;
        ps = new LibLedger.LeafProof[](n);
        for (uint256 i = 0; i < n; i++) {
            ps[i] = _proof(_i(p, i));
        }
    }

    function test_leafHash() public view {
        uint256 i;
        for (; _has(_i(".leafHash", i)); i++) {
            string memory p = _i(".leafHash", i);
            bytes32 got = LibLedgerProof.leafHash(
                vm.parseJsonAddress(json, string.concat(p, ".account")),
                _u64(string.concat(p, ".charged")),
                _u64(string.concat(p, ".credited"))
            );
            assertEq(got, vm.parseJsonBytes32(json, string.concat(p, ".hash")), p);
        }
        assertGt(i, 0);
    }

    function test_nodeHash() public view {
        uint256 i;
        for (; _has(_i(".nodeHash", i)); i++) {
            string memory p = _i(".nodeHash", i);
            bytes32 got = LibLedgerProof.nodeHash(
                vm.parseJsonBytes32(json, string.concat(p, ".left.hash")),
                _u64(string.concat(p, ".left.charged")),
                _u64(string.concat(p, ".left.credited")),
                vm.parseJsonBytes32(json, string.concat(p, ".right.hash")),
                _u64(string.concat(p, ".right.charged")),
                _u64(string.concat(p, ".right.credited"))
            );
            assertEq(got, vm.parseJsonBytes32(json, string.concat(p, ".hash")), p);
        }
        assertGt(i, 0);
    }

    function test_headerHash() public view {
        uint256 i;
        for (; _has(_i(".headerHash", i)); i++) {
            string memory p = _i(".headerHash", i);
            assertEq(
                h.headerHash(_header(string.concat(p, ".header"))),
                vm.parseJsonBytes32(json, string.concat(p, ".hash")),
                p
            );
        }
        assertGt(i, 0);
    }

    /// The ledger header hash is the block hash's last word (SPEC §1.6).
    function test_blockHash() public view {
        uint256 i;
        for (; _has(_i(".blockHash", i)); i++) {
            string memory p = _i(".blockHash", i);
            bytes32 got = LibEpochChain.blockHash(
                vm.parseJsonBytes32(json, string.concat(p, ".parent")),
                vm.parseUint(vm.parseJsonString(json, string.concat(p, ".epochId"))),
                vm.parseJsonBytes32(json, string.concat(p, ".merkleRoot")),
                vm.parseUint(vm.parseJsonString(json, string.concat(p, ".totalUSDC"))),
                h.headerHash(_header(string.concat(p, ".header")))
            );
            assertEq(got, vm.parseJsonBytes32(json, string.concat(p, ".hash")), p);
        }
        assertGt(i, 0);
    }

    /// Each tree: the reference builder gives the same top, sums, depth and
    /// paths; every proof resolves to its leaf; every non-member to zeros.
    function test_trees() public {
        uint256 t;
        for (; _has(_i(".trees", t)); t++) {
            string memory p = _i(".trees", t);
            uint256 count = vm.parseJsonUint(json, string.concat(p, ".count"));
            bytes32 tree = vm.parseJsonBytes32(json, string.concat(p, ".tree"));
            uint64 C = _u64(string.concat(p, ".charged"));
            uint64 R = _u64(string.concat(p, ".credited"));

            LedgerTree.Leaf[] memory ls = new LedgerTree.Leaf[](count);
            for (uint256 i = 0; i < count; i++) {
                string[] memory l = vm.parseJsonStringArray(json, _i(string.concat(p, ".leaves"), i));
                ls[i] = LedgerTree.Leaf(vm.parseAddress(l[0]), uint64(vm.parseUint(l[1])), uint64(vm.parseUint(l[2])));
            }
            LedgerTree.Node[][] memory L = LedgerTree.build(ls);
            LibLedger.Header memory hd = LedgerTree.header(L, count, 0, 0);
            assertEq(hd.tree, tree, p);
            assertEq(hd.charged, C, p);
            assertEq(hd.credited, R, p);
            if (count > 0) {
                assertEq(LibLedgerProof.depth(count), vm.parseJsonUint(json, string.concat(p, ".depth")), p);
            }

            h.setRoot(tree, C, R, uint32(count));
            LibLedger.LeafProof[] memory ps = _proofs(string.concat(p, ".proofs"));
            assertEq(ps.length, count, p);
            for (uint256 i = 0; i < ps.length; i++) {
                assertEq(ps[i].path, LedgerTree.path(L, 0, ps[i].index), p);
                LibLedger.LeafProof[] memory one = new LibLedger.LeafProof[](1);
                one[0] = ps[i];
                (uint64 c, uint64 r) = h.resolve(ps[i].account, one);
                assertEq(c, ps[i].charged, p);
                assertEq(r, ps[i].credited, p);
            }
            for (uint256 k = 0; _has(_i(string.concat(p, ".nonMembers"), k)); k++) {
                string memory q = _i(string.concat(p, ".nonMembers"), k);
                address who = vm.parseJsonAddress(json, string.concat(q, ".account"));
                (uint64 c, uint64 r) = h.resolve(who, _proofs(string.concat(q, ".proofs")));
                assertEq(c + r, 0, q);
            }
        }
        assertGe(t, 10);
    }
}
