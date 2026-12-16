// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

/// @title LibEpochChain
/// @notice The epoch block hash chain: the protocol's Protocol_Randomness
/// source. Whitepaper v2 derives Block Builder selection (E.7), hidden
/// verification sampling, Evaluator verification-subset selection and spot
/// checks from a finalized Protocol_Randomness, but leaves its production to
/// the consensus architecture. This chain is that production.
///
/// Ranking-round leader election is NOT derived from it: v2 D.2 makes that a
/// strict round-robin over Round_ID, with no randomness.
///
/// @dev Kept in a library rather than inline in SettlementFacet so the exact
/// preimage is one definition with one test, shared by the facet and by
/// contracts/tests/EpochBlockHash.t.sol. The Go side is pkg/consensus/selection, and
/// pkg/consensus/selection/testvectors/block_hash.json is the referee between them.
library LibEpochChain {
    /// @notice Preimage byte that leads every block hash.
    /// @dev Exists so TEL-39 can define a v2 preimage committing to the
    /// Epoch_State_Root without breaking the chain: the parent enters as an
    /// opaque bytes32, so a v2 block still chains onto a v1 parent.
    uint8 internal constant VERSION = 1;

    /// @notice Parent hash of the first epoch ever chained.
    /// @dev Deliberately NOT bytes32(0). Zero is already overloaded as "unset"
    /// throughout AppStorage — see the nextEpochToSettle note — so a zero parent
    /// could not be distinguished from a slot that was never written.
    bytes32 internal constant GENESIS = keccak256("TELEGRAPH_EPOCH_GENESIS_V1");

    /// @notice The epoch block hash.
    /// @dev Every field is a submitEpoch argument or derived from one. That is
    /// the load-bearing property: anyone replaying EpochBlockChained events off
    /// Base reconstructs the entire chain with zero trust in any node's
    /// database. Do not add a field only the submitting node knows.
    function blockHash(
        bytes32 parentHash,
        uint256 epochId,
        bytes32 merkleRoot,
        uint256 totalUSDC,
        bytes32 deductionsHash
    ) internal pure returns (bytes32) {
        return keccak256(
            abi.encodePacked(VERSION, parentHash, epochId, merkleRoot, totalUSDC, deductionsHash)
        );
    }

    // ── Deterministic selection ──────────────────────────────────────────────
    //
    // Only blockBuilderIndex is here, and only because it is the cross-language
    // drift guard: one formula checked against Solidity on shared vectors is
    // what proves the two encodings of `index` agree. Anything else has no
    // on-chain caller, and two unused implementations checking each other is not
    // a safeguard — add them alongside the ticket that actually selects someone,
    // against the vectors that already pin the Go side.
    //
    // Modulo bias is accepted deliberately: with n <= 256 against a 256-bit
    // digest the bias is around 2^-248. Do not "fix" it with rejection
    // sampling — pkg/consensus/selection would no longer agree.

    /// @notice H(seed ‖ domain ‖ epoch) mod n. `domain` separates mechanisms
    /// that would otherwise collide on the same (seed, epoch) pair.
    function index(bytes32 seed, bytes memory domain, uint256 epoch, uint256 n)
        internal
        pure
        returns (uint256)
    {
        require(n > 0, "empty validator set");
        return uint256(keccak256(abi.encodePacked(seed, domain, epoch))) % n;
    }

    /// @notice Whitepaper v2 E.7:
    /// H(Protocol_Randomness ‖ "block" ‖ Period_ID) mod |V|.
    function blockBuilderIndex(bytes32 seed, uint256 periodId, uint256 n)
        internal
        pure
        returns (uint256)
    {
        return index(seed, bytes("block"), periodId, n);
    }
}
