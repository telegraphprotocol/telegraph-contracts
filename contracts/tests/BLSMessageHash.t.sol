// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";

/// Cross-checks the Consensus_Message preimage SettlementFacet.submitEpoch
/// signs over, keccak256(abi.encode(chainid, version, setId, sequence, root)),
/// against pkg/crypto/bls's shared test vectors: Go and Solidity must agree on
/// the exact bytes, the class of bug the 2026-07-30 audit already caught once
/// (Go hashing different fields than Solidity).
contract BLSMessageHashTest is Test {
    /// @dev forge decodes a JSON object as a tuple with its keys sorted
    /// ALPHABETICALLY, so this field order is load-bearing.
    struct ConsensusVec {
        uint256 chainId; // chain_id
        bytes32 hash; // hash
        bytes32 protocolStateRoot; // protocol_state_root
        uint256 protocolVersion; // protocol_version
        uint256 stateSequence; // state_sequence
        bytes32 validatorSetId; // validator_set_id
    }

    function test_ConsensusMessageMatchesGoSharedVectors() public view {
        string memory json = vm.readFile("../pkg/crypto/bls/testvectors/message_preimage.json");
        ConsensusVec[] memory vecs = abi.decode(vm.parseJson(json), (ConsensusVec[]));
        assertGt(vecs.length, 0, "no vectors loaded");

        for (uint256 i = 0; i < vecs.length; i++) {
            ConsensusVec memory v = vecs[i];
            bytes32 got = keccak256(
                abi.encode(v.chainId, v.protocolVersion, v.validatorSetId, v.stateSequence, v.protocolStateRoot)
            );
            assertEq(got, v.hash, string.concat("preimage mismatch at vector ", vm.toString(i)));
        }
    }
}
