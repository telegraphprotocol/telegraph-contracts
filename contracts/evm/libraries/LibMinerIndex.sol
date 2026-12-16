// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

/// @title LibMinerIndex
/// @notice A miner registration by its intentId (keccak(miner, yamlHash,
/// block.number): one per registration). One new slot a registration both
/// refuses a duplicate intentId and answers getEntitiesForIntent, where
/// usedIntentIds, intentToEntities and entityIntentId took four (AppStorage
/// keeps those fields, unused). Append-only once deployed.
library LibMinerIndex {
    bytes32 internal constant POSITION = keccak256("telegraph.minerindex.v1");

    struct Layout {
        mapping(bytes32 => uint256) byIntentId;
        /// A registration's pending transfer (offerMiner), 0 for none.
        mapping(uint256 => address) offer;
    }

    function layout() internal pure returns (Layout storage l) {
        bytes32 position = POSITION;
        assembly {
            l.slot := position
        }
    }
}
