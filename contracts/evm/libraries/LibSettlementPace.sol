// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

/// @title LibSettlementPace
/// @notice The least time between two accepted blocks (audit D-C06), in its
/// own diamond storage slot. A withdrawal unlocks after `withdrawBlocks`
/// accepted blocks, and nothing else paced them, so a stolen node key could
/// send two empty blocks back to back and unlock every pending withdrawal
/// (its own included) within minutes. 0 = off.
library LibSettlementPace {
    bytes32 internal constant POSITION = keccak256("telegraph.settlementpace.v1");

    struct Layout {
        uint64 minSpacing; // seconds
        uint64 lastAcceptedAt; // when the last block completed
    }

    function layout() internal pure returns (Layout storage l) {
        bytes32 position = POSITION;
        assembly {
            l.slot := position
        }
    }
}
