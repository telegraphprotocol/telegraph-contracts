// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import "../evm/libraries/LibEpochChain.sol";

/// @title Shared Go <-> Solidity vectors for the epoch block hash chain.
///
/// @dev The Go side of this file is pkg/consensus/selection; the referee is
/// pkg/consensus/selection/testvectors/block_hash.json, which BOTH sides read. Two
/// independent implementations of the same preimage drift silently — the epoch
/// preimage already has, twice — and a drift here is a fork: two validators
/// deriving different randomness from the same chain.
///
/// Regenerate the vectors only for a deliberate encoding change:
///   go test ./pkg/consensus/selection -run TestVectors -update
/// then run this file. If it fails afterwards, Solidity has not been updated to
/// match, which is exactly what these vectors exist to catch.
contract EpochBlockHashTest is Test {
    /// @dev forge encodes a JSON object as an ABI tuple with its keys sorted
    /// ALPHABETICALLY, so these field orders are load-bearing. Renaming a JSON
    /// key can silently reshuffle the decode.
    struct BlockVec {
        bytes32 blockHash; // block_hash
        uint256[] deductionAmounts; // deduction_amounts
        address[] deductionWallets; // deduction_wallets
        bytes32 deductionsHash; // deductions_hash: the block's fifth word, now the ledger header hash
        uint256 epochId; // epoch_id
        bytes32 merkleRoot; // merkle_root
        string name; // name
        bytes32 parentHash; // parent_hash
        uint256 totalUsdc; // total_usdc
    }

    struct BuilderVec {
        uint256 epoch;
        uint256 index;
        uint256 n;
        bytes32 seed;
    }

    string internal json;

    function setUp() public {
        json = vm.readFile("../pkg/consensus/selection/testvectors/block_hash.json");
    }

    function test_GenesisMatchesGo() public view {
        assertEq(
            LibEpochChain.GENESIS,
            vm.parseJsonBytes32(json, ".genesis_block_hash"),
            "LibEpochChain.GENESIS has drifted from selection.GenesisBlockHash"
        );
        assertTrue(LibEpochChain.GENESIS != bytes32(0), "genesis must not be zero");
        assertEq(uint256(LibEpochChain.VERSION), vm.parseJsonUint(json, ".version"), "version byte");
    }

    function test_BlockHashVectors() public view {
        BlockVec[] memory vecs = abi.decode(vm.parseJson(json, ".blocks"), (BlockVec[]));
        assertGt(vecs.length, 0, "no block vectors loaded");

        for (uint256 i = 0; i < vecs.length; i++) {
            BlockVec memory v = vecs[i];

            assertEq(
                LibEpochChain.blockHash(
                    v.parentHash, v.epochId, v.merkleRoot, v.totalUsdc, v.deductionsHash
                ),
                v.blockHash,
                v.name
            );
        }
    }

    function test_BlockBuilderIndexVectors() public view {
        BuilderVec[] memory vecs = abi.decode(vm.parseJson(json, ".block_builder"), (BuilderVec[]));
        assertGt(vecs.length, 0, "no block-builder vectors loaded");
        for (uint256 i = 0; i < vecs.length; i++) {
            BuilderVec memory v = vecs[i];
            assertEq(LibEpochChain.blockBuilderIndex(v.seed, v.epoch, v.n), v.index);
        }
    }

    /// Altering any committed field of epoch k changes every hash from k
    /// onward, and none before it. This is what parent_hash = "the previous
    /// epoch's merkle root" never did.
    function test_TamperPropagatesForward() public pure {
        uint256[] memory ids = new uint256[](10);
        for (uint256 i = 0; i < 10; i++) {
            ids[i] = i;
        }

        bytes32[] memory original = _chain(ids, type(uint256).max, 0);

        // Bump epoch 4's totalUSDC by one.
        bytes32[] memory tampered = _chain(ids, 4, 1);

        for (uint256 i = 0; i < 4; i++) {
            assertEq(tampered[i], original[i], "a block before the tamper point changed");
        }
        for (uint256 i = 4; i < ids.length; i++) {
            assertTrue(tampered[i] != original[i], "a block after the tamper point did not change");
        }
    }

    /// Some diamonds have epochs the node never submitted (audit MF-14), so the
    /// chain links settlement order, not id order — and it commits to the ids,
    /// so the gap cannot be papered over.
    function test_NonContiguousEpochsChain() public pure {
        uint256[] memory sparse = new uint256[](4);
        sparse[0] = 1;
        sparse[1] = 2;
        sparse[2] = 5;
        sparse[3] = 9;

        uint256[] memory dense = new uint256[](4);
        dense[0] = 1;
        dense[1] = 2;
        dense[2] = 3;
        dense[3] = 4;

        bytes32[] memory a = _chain(sparse, type(uint256).max, 0);
        bytes32[] memory b = _chain(dense, type(uint256).max, 0);

        assertTrue(a[3] != b[3], "epoch ids are not committed to");
    }

    function test_EmptyValidatorSetReverts() public {
        vm.expectRevert(bytes("empty validator set"));
        this.callBlockBuilderIndex(bytes32(uint256(1)), 0, 0);
    }

    function callBlockBuilderIndex(bytes32 seed, uint256 periodId, uint256 n)
        external
        pure
        returns (uint256)
    {
        return LibEpochChain.blockBuilderIndex(seed, periodId, n);
    }

    /// Builds a chain over `ids`, optionally adding `bump` to the totalUSDC of
    /// the entry at index `tamperAt`. Parents link to the previous entry, not
    /// to id - 1.
    function _chain(uint256[] memory ids, uint256 tamperAt, uint256 bump)
        internal
        pure
        returns (bytes32[] memory hashes)
    {
        hashes = new bytes32[](ids.length);
        bytes32 parent = LibEpochChain.GENESIS;
        for (uint256 i = 0; i < ids.length; i++) {
            uint256 totalUSDC = 1000 * (i + 1);
            if (i == tamperAt) {
                totalUSDC += bump;
            }
            parent = LibEpochChain.blockHash(
                parent,
                ids[i],
                keccak256(abi.encodePacked("root", i)),
                totalUSDC,
                keccak256(abi.encodePacked("ded", i))
            );
            hashes[i] = parent;
        }
    }
}
