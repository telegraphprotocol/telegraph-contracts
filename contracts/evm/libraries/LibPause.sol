// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

/// @title LibPause
/// @notice The owner's emergency stop (audit F-03). While paused, nothing the
/// node key does with money runs: epoch settlement, swap tranches, x402
/// credits, job resolution, proposing or activating entitlement roots. What
/// users do keeps working: deposits, withdrawals, and claims against roots
/// that are already live. Set by SettlementFacet.pause and unpause.
library LibPause {
    bytes32 internal constant POSITION = keccak256("telegraph.pause.v1");

    struct Layout {
        bool paused;
    }

    function layout() internal pure returns (Layout storage l) {
        bytes32 position = POSITION;
        assembly {
            l.slot := position
        }
    }

    function whenNotPaused() internal view {
        require(!layout().paused, "paused");
    }
}
