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
        /// A miner address's authorised endpoint price (μUSDC, its latest
        /// registration's minPriceUsdc): job settlement charges each payable
        /// call at it (Ahmad, 18 Dec #13). 0 for an address priced before this
        /// change, which settles at the job's quote. LibMinerRegistryOps writes.
        mapping(address => uint96) priceByAddress;
        /// A registration's last price raise: a job created at or before it
        /// settles at the price before it (GHSA-83qh).
        mapping(uint256 => PriceRaise) raised;
    }

    struct PriceRaise {
        uint96 before;
        uint40 at;
    }

    function layout() internal pure returns (Layout storage l) {
        bytes32 position = POSITION;
        assembly {
            l.slot := position
        }
    }
}
