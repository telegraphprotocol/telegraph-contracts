// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";

/// @title LibEpochMeta
/// @notice A settled epoch's totals and state sequence in one storage slot, in
/// its own diamond storage. They used to take four new slots per epoch in
/// AppStorage (epochTotalUSDC, epochNetUSDC, epochStateSequence, epochSettled);
/// a new slot is the costliest write (111k gas on Sepolia's pricing).
///
/// An epoch is settled once its stateSequence is set, which is never 0.
/// Epochs settled before this library keep their values in AppStorage, and
/// every read falls back to them, so the replay guard and the views still see
/// every past epoch.
library LibEpochMeta {
    bytes32 internal constant POSITION = keccak256("telegraph.epochmeta.v1");

    struct Meta {
        uint96 totalUSDC;
        uint96 netUSDC;
        uint64 stateSequence;
    }

    struct Layout {
        mapping(uint256 => Meta) meta;
    }

    function layout() internal pure returns (Layout storage l) {
        bytes32 position = POSITION;
        assembly {
            l.slot := position
        }
    }

    /// @notice Marks `epochId` settled with its gross total and state sequence.
    function setChained(uint256 epochId, uint256 totalUSDC, uint256 stateSequence) internal {
        require(totalUSDC <= type(uint96).max, "epoch total too large");
        require(stateSequence != 0 && stateSequence <= type(uint64).max, "bad state sequence");
        layout().meta[epochId] = Meta(uint96(totalUSDC), 0, uint64(stateSequence));
    }

    /// @notice The post-fee USDC of `epochId`; after setChained, in the same transaction.
    function setNet(uint256 epochId, uint256 netUSDC) internal {
        require(netUSDC <= type(uint96).max, "epoch net too large");
        layout().meta[epochId].netUSDC = uint96(netUSDC);
    }

    function settled(uint256 epochId) internal view returns (bool) {
        return layout().meta[epochId].stateSequence != 0 || DiamondStorage.getStorage().epochSettled[epochId];
    }

    function stateSequence(uint256 epochId) internal view returns (uint256) {
        uint64 s = layout().meta[epochId].stateSequence;
        return s != 0 ? s : DiamondStorage.getStorage().epochStateSequence[epochId];
    }

    function totalUSDC(uint256 epochId) internal view returns (uint256) {
        Meta storage m = layout().meta[epochId];
        return m.stateSequence != 0 ? m.totalUSDC : DiamondStorage.getStorage().epochTotalUSDC[epochId];
    }

    function netUSDC(uint256 epochId) internal view returns (uint256) {
        Meta storage m = layout().meta[epochId];
        return m.stateSequence != 0 ? m.netUSDC : DiamondStorage.getStorage().epochNetUSDC[epochId];
    }
}
