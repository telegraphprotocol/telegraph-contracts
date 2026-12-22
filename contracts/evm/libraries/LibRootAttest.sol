// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./LibEntitlement.sol";

/// @title LibRootAttest
/// @notice A ledger or entitlement root activates only once someone vouched
/// for it (Decision 19): the guardian (the watcher, after it rebuilt the
/// accounting) or the owner (tier 2, recovery after review). An offline watcher
/// sends no veto, so silence must not mean yes. Roots are cumulative: an
/// attestation through sequence S lets the newest root at or below S activate
/// and supersede the older ones. With an activation delay of 0 (test chains
/// only) roots activate at settlement and no attestation is asked.
///
/// Own diamond storage slot. Append-only once deployed.
library LibRootAttest {
    bytes32 internal constant POSITION = keccak256("telegraph.rootattest.v1");

    struct Layout {
        uint64 verifiedThrough; // State_Sequence the newest attestation covers
    }

    function layout() internal pure returns (Layout storage l) {
        bytes32 position = POSITION;
        assembly {
            l.slot := position
        }
    }

    function verified(uint256 seq) internal view returns (bool) {
        return seq <= layout().verifiedThrough || LibEntitlement.delay(LibEntitlement.layout()) == 0;
    }
}
