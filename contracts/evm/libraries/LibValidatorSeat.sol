// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

/// @title LibValidatorSeat
/// @notice Managers the owner (tier 1) approved to register while validator
/// registration stays closed. One use each: registering consumes it. An
/// approval only lets that manager post its own stake and proof of
/// possession; it grants no other role (Decision 16).
///
/// Own diamond storage slot. Append-only once deployed.
library LibValidatorSeat {
    bytes32 internal constant POSITION = keccak256("telegraph.validatorseat.v1");

    struct Layout {
        mapping(address => bool) approved;
    }

    function layout() internal pure returns (Layout storage l) {
        bytes32 position = POSITION;
        assembly {
            l.slot := position
        }
    }
}
