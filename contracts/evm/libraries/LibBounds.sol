// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

/// @title LibBounds
/// @notice Upper bounds on owner economic setters (audit M4), so a mistake or a
/// stolen setter key cannot push a value past what the protocol is built for.
/// The owner may move a bound (AdminFacet.setParamBounds), so nothing is locked
/// in; until then each is its default.
///
/// Own diamond storage slot. Append-only once deployed.
library LibBounds {
    bytes32 internal constant POSITION = keccak256("telegraph.bounds.v1");

    /// 10x: beta 3's top demand tier.
    uint256 internal constant MAX_DEMAND_MULTIPLIER_BPS = 100_000;
    /// 1,000 gwei: ~10x Monad's 100 gwei base fee; Ethereum and Base run far below.
    uint256 internal constant MAX_GAS_REFUND_PRICE = 1_000 gwei;
    /// 100 USDC: 100x beta 3's job price.
    uint256 internal constant MAX_JOB_BASE_PRICE = 100e6;
    /// Miners keep at least 20% of revenue (beta 3: 40%).
    uint256 internal constant MIN_MINER_BPS = 2_000;

    struct Layout {
        bool set;
        uint32 maxDemandMultiplierBps;
        uint64 maxGasRefundPrice;
        uint64 maxJobBasePrice;
        uint16 minMinerBps;
    }

    event ParamBoundsSet(
        uint256 maxDemandMultiplierBps, uint256 maxGasRefundPrice, uint256 maxJobBasePrice, uint256 minMinerBps
    );

    function layout() internal pure returns (Layout storage l) {
        bytes32 position = POSITION;
        assembly {
            l.slot := position
        }
    }

    /// The bounds in force: the defaults until the owner sets them.
    function get()
        internal
        view
        returns (uint256 maxDemandMultiplierBps, uint256 maxGasRefundPrice, uint256 maxJobBasePrice, uint256 minMinerBps)
    {
        Layout storage l = layout();
        if (!l.set) return (MAX_DEMAND_MULTIPLIER_BPS, MAX_GAS_REFUND_PRICE, MAX_JOB_BASE_PRICE, MIN_MINER_BPS);
        return (l.maxDemandMultiplierBps, l.maxGasRefundPrice, l.maxJobBasePrice, l.minMinerBps);
    }

    function set(uint256 maxDemandMultiplierBps, uint256 maxGasRefundPrice, uint256 maxJobBasePrice, uint256 minMinerBps)
        internal
    {
        require(
            maxDemandMultiplierBps >= 10_000 && maxDemandMultiplierBps <= type(uint32).max
                && maxGasRefundPrice <= type(uint64).max && maxJobBasePrice <= type(uint64).max && minMinerBps <= 10_000,
            "bounds out of range"
        );
        Layout storage l = layout();
        l.set = true;
        l.maxDemandMultiplierBps = uint32(maxDemandMultiplierBps);
        l.maxGasRefundPrice = uint64(maxGasRefundPrice);
        l.maxJobBasePrice = uint64(maxJobBasePrice);
        l.minMinerBps = uint16(minMinerBps);
        emit ParamBoundsSet(maxDemandMultiplierBps, maxGasRefundPrice, maxJobBasePrice, minMinerBps);
    }
}
