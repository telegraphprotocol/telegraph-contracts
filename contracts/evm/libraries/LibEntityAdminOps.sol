// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibDiamond.sol";
import "./LibRegistrationAuth.sol";

/// @title LibEntityAdminOps
/// @notice IntentRegistryFacet's curated registrations: a collector (by an
/// admin, or by anyone the registration approver approved, see
/// LibRegistrationAuth), and the backup WASM module every intent without a
/// champion falls back to. A linked library run through delegatecall on the
/// diamond's storage with the caller's msg.sender; separate only so every
/// piece deploys in one transaction under EIP-7825. The facet's design notes
/// apply unchanged.
library LibEntityAdminOps {
    uint8 internal constant ENTITY_COLLECTOR = 1;

    bytes32 private constant APPROVE_COLLECTOR_TYPEHASH = keccak256(
        "ApproveCollector(address registrant,string yamlUrl,bytes32 yamlHash,address feeAddress,uint256 deadline)"
    );

    // Same signatures as IntentRegistryFacet's (and IIntentEvents'), so the logs
    // are identical. LinkedLibraryEvents.t.sol checks every selector.
    event IntentRegistered(
        uint256 indexed registrationId,
        address indexed registrant,
        uint8 entityType,
        bytes32 intentId,
        string contentUrl,
        bytes32 contentHash
    );
    event BackupWasmRegistered(
        uint256 indexed registrationId, address indexed author, bytes32 wasmHash, string wasmUrl
    );

    /// @notice registerCollector: admin only.
    function registerCollector(string calldata yamlUrl, bytes32 yamlHash, address feeAddress)
        external
        returns (uint256 registrationId)
    {
        _onlyAdmin();
        return _registerCollector(msg.sender, yamlUrl, yamlHash, feeAddress);
    }

    /// @notice registerCollectorApproved: the registration approver approved
    /// exactly this collector, for the caller, who owns the record and pays
    /// the gas. approvedBy records the approver.
    function registerCollectorApproved(
        string calldata yamlUrl,
        bytes32 yamlHash,
        address feeAddress,
        uint256 deadline,
        bytes calldata approval
    ) external returns (uint256 registrationId) {
        address approver = LibRegistrationAuth.consume(
            keccak256(
                abi.encode(
                    APPROVE_COLLECTOR_TYPEHASH, msg.sender, keccak256(bytes(yamlUrl)), yamlHash, feeAddress, deadline
                )
            ),
            deadline,
            approval
        );
        return _registerCollector(approver, yamlUrl, yamlHash, feeAddress);
    }

    /// @dev The collector is msg.sender, its owner; `approvedBy` the admin
    /// itself or the approver.
    function _registerCollector(address approvedBy, string calldata yamlUrl, bytes32 yamlHash, address feeAddress)
        private
        returns (uint256 registrationId)
    {
        require(bytes(yamlUrl).length > 0, "IntentRegistryFacet: empty URL");
        require(yamlHash != bytes32(0), "IntentRegistryFacet: empty hash");
        require(feeAddress != address(0), "IntentRegistryFacet: zero fee address");

        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        ds.collectorCounter++;
        registrationId = ds.collectorCounter;

        // Dedup by yamlHash — each unique YAML may only be registered once.
        // Collectors are NOT mapped into intentToEntities; they are decoupled from intents.
        require(!ds.usedCollectorIntentIds[yamlHash], "IntentRegistryFacet: duplicate collector yaml hash");
        ds.usedCollectorIntentIds[yamlHash] = true;

        ds.collectorRecords[registrationId] = DiamondStorage.CollectorRecord({
            collector: msg.sender,
            intentId: bytes32(0),
            yamlUrl: yamlUrl,
            yamlHash: yamlHash,
            feeAddress: feeAddress,
            active: true,
            approvedBy: approvedBy
        });

        emit IntentRegistered(registrationId, msg.sender, ENTITY_COLLECTOR, bytes32(0), yamlUrl, yamlHash);
    }

    /// @notice registerBackupWasm: admin only, no bond, bound to no intent.
    function registerBackupWasm(bytes32 wasmHash, string calldata wasmUrl) external returns (uint256 registrationId) {
        _onlyAdmin();
        require(wasmHash != bytes32(0), "IntentRegistryFacet: empty hash");
        require(bytes(wasmUrl).length > 0, "IntentRegistryFacet: empty URL");

        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();

        ds.wasmCounter++;
        registrationId = ds.wasmCounter;

        // No dedup-by-hash guard, and it takes no slot: admin-only, and nodes
        // never evaluate a backup (retired), so it cannot retry an evaluation.
        ds.wasmRecords[registrationId] = DiamondStorage.WasmRecord({
            author: msg.sender,
            intentId: bytes32(0),
            wasmHash: wasmHash,
            wasmUrl: wasmUrl,
            intent: "",
            active: true,
            bondAmount: 0,
            // No author to pay, and no runnable endpoint: the "nobody ever set
            // one" sentinels.
            feeAddress: address(0),
            wasmRunnableUrl: ""
        });

        emit BackupWasmRegistered(registrationId, msg.sender, wasmHash, wasmUrl);
    }

    function _onlyAdmin() private view {
        LibDiamond.enforceIsContractOwner();
    }
}
