// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./BLS.sol";

/// @title LibBLSOps
/// @notice BLS12-381 verification (BLS.sol) as one linked library shared by
/// the facets that check signatures: SettlementFacet (the epoch quorum),
/// JobFacet (job resolution) and ValidatorRegistryFacet (proof of
/// possession). The pairing and hash-to-curve code is the largest single
/// piece of those facets, so keeping one copy here is what lets each of them
/// deploy in one transaction under EIP-7825. View-only and stateless: the
/// results are exactly BLS.sol's.
library LibBLSOps {
    function verify(bytes memory signature, bytes32 message, bytes memory pubkey) external view returns (bool) {
        return BLS.verify(signature, message, pubkey);
    }

    function verifyPoP(bytes memory signature, bytes32 message, bytes memory pubkey) external view returns (bool) {
        return BLS.verifyPoP(signature, message, pubkey);
    }

    function verifyAggregate(bytes memory aggSig, bytes32 message, bytes[] memory pubkeys)
        external
        view
        returns (bool)
    {
        return BLS.verifyAggregate(aggSig, message, pubkeys);
    }
}
