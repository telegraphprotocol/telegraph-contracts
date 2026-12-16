// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./IIntentEvents.sol";

/**
 * @title IIntentRegistry
 * @notice Unified registration interface for collectors and WASM script authors,
 *         plus a cross-entity intent lookup. Miner registration lives in
 *         IMinerRegistry — this interface intentionally omits registerMiner /
 *         getMiner / minerCount to avoid diamond selector collisions.
 *
 *         Events are inherited from IIntentEvents and defined there only.
 */
interface IIntentRegistry is IIntentEvents {

    function registerCollector(
        string calldata yamlUrl,
        bytes32 yamlHash,
        address feeAddress
    ) external returns (uint256 registrationId);

    function registerWasm(
        bytes32 wasmHash,
        string calldata wasmUrl,
        string calldata intent,
        address feeAddress,
        string calldata wasmRunnableUrl
    ) external returns (uint256 registrationId);

    function deregisterEntity(uint256 registrationId, uint8 entityType) external;

    function getEntity(uint256 registrationId, uint8 entityType)
        external view returns (
            address registrant,
            bytes32 intentId,
            string memory contentUrl,
            bytes32 contentHash,
            bool active
        );

    function entityCount(uint8 entityType) external view returns (uint256);

    function getDeregisteredIdCount(uint8 entityType) external view returns (uint256);

    function getDeregisteredIdAtIndex(uint8 entityType, uint256 index)
        external view returns (uint256);

    function getEntitiesForIntent(bytes32 intentId)
        external view returns (
            uint256[] memory minerIds,
            uint256[] memory wasmIds
        );

    function getCollector(uint256 registrationId)
        external view returns (
            address collector,
            bytes32 intentId,
            string memory yamlUrl,
            bytes32 yamlHash,
            address feeAddress,
            bool active,
            address approvedBy
        );

    function getWasm(uint256 registrationId)
        external view returns (
            address author,
            bytes32 intentId,
            bytes32 wasmHash,
            string memory wasmUrl,
            string memory intent,
            bool active,
            uint256 bondAmount,
            address feeAddress,
            string memory wasmRunnableUrl
        );
}
