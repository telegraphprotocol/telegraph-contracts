// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./LibWasmIndex.sol";
import "./DiamondStorage.sol";
import "./LibDiamond.sol";
import "./LibMinerBond.sol";
import "./LibIntentCatalog.sol";

/// @title LibEntityRegistryOps
/// @notice The bodies of IntentRegistryFacet's WASM module registration
/// (permissionless, USD-fixed bond) and deregistration. The admin registrations
/// (collectors, the backup module) are in LibEntityAdminOps. A linked library run by the facet through
/// delegatecall, on the diamond's storage and with the caller's msg.sender,
/// exactly as the facet's own code did; separate only so the facet deploys in
/// one transaction under EIP-7825. The facet's design notes apply unchanged.
library LibEntityRegistryOps {
    /// Same values as IntentRegistryFacet's public constants.
    uint8 internal constant ENTITY_MINER = 0;
    uint8 internal constant ENTITY_COLLECTOR = 1;
    uint8 internal constant ENTITY_WASM_AUTHOR = 2;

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
    event EntityDeregistered(uint256 indexed registrationId, address indexed registrant, uint8 entityType);
    event WasmRegistered(
        uint256 indexed registrationId,
        address indexed author,
        bytes32 indexed intentId,
        string intent,
        bytes32 wasmHash,
        string wasmUrl,
        address feeAddress,
        string wasmRunnableUrl
    );
    event EntityBondPosted(address indexed from, uint256 indexed registrationId, uint256 usdc);
    event EntityBondReleased(address indexed to, uint256 usdc, uint64 unlockAt);

    /// @notice A WASM module owned by `author` (registerWasm, registerWasmFor
    /// once the signature checks out). The author pays the bond.
    function registerWasm(
        address author,
        bytes32 wasmHash,
        string calldata wasmUrl,
        string calldata intent,
        address feeAddress,
        string calldata wasmRunnableUrl
    ) external returns (uint256 registrationId) {
        require(wasmHash != bytes32(0), "IntentRegistryFacet: empty hash");
        require(bytes(wasmUrl).length > 0, "IntentRegistryFacet: empty URL");
        require(bytes(intent).length > 0, "IntentRegistryFacet: empty intent");
        // Required, exactly as registerMiner and registerCollector require
        // theirs: a zero address must not quietly bind the payout to a hot key.
        require(feeAddress != address(0), "IntentRegistryFacet: zero fee address");
        // Required: a node scores a candidate at this endpoint before it
        // downloads the binary.
        require(bytes(wasmRunnableUrl).length > 0, "IntentRegistryFacet: empty runnable URL");

        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();

        // Adapter bond: USD-fixed, paid in USDC (Ahmed, 2026-10-14). Released
        // in full on deregistration, never slashed. bondAmount records the
        // USDC held.
        uint256 bond = LibMinerBond.post(LibMinerBond.layout(), author, LibMinerBond.layout().adapterUsd);
        ds.wasmCounter++;
        registrationId = ds.wasmCounter;

        bytes32 intentId = keccak256(bytes(intent));

        // A scoring module serves a family, so it is registered on a prefix;
        // the family's intents use it (LibIntentCatalog).
        require(LibIntentCatalog.isPrefix(intentId), "IntentRegistryFacet: not a registered prefix");

        // Once per binary, globally and forever (deregistering keeps the slot):
        // each registration draws a fresh evaluation sample, so re-registering
        // an unchanged file is a retry until it passes by chance. Trade-off
        // (Ahmed accepts it): a front-runner who copies a binary becomes its
        // author and pays the bond. Not keyed on intentId, which would block
        // champion replacement.
        require(!ds.usedWasmRegistrations[wasmHash], "IntentRegistryFacet: duplicate wasm hash");
        ds.usedWasmRegistrations[wasmHash] = true;

        ds.wasmRecords[registrationId] = DiamondStorage.WasmRecord({
            author: author,
            intentId: intentId,
            wasmHash: wasmHash,
            wasmUrl: wasmUrl,
            intent: intent,
            active: true,
            bondAmount: bond, // USDC actually held (LibMinerBond.total counts it)
            feeAddress: feeAddress,
            wasmRunnableUrl: wasmRunnableUrl
        });
        if (bond > 0) {
            LibMinerBond.layout().adapterUsdc[registrationId] = bond;
            emit EntityBondPosted(author, registrationId, bond);
        }

        // Indexed apart from miners, whose ids overlap these (AUD-03).
        LibWasmIndex.layout().intentToWasms[intentId].push(registrationId);

        emit IntentRegistered(registrationId, author, ENTITY_WASM_AUTHOR, intentId, wasmUrl, wasmHash);
        // The intent name in the clear — IntentRegistered above only has the hash.
        emit WasmRegistered(registrationId, author, intentId, intent, wasmHash, wasmUrl, feeAddress, wasmRunnableUrl);
    }

    /// @notice deregisterEntity / deregisterEntityFor for `principal`.
    function deregister(address principal, uint256 registrationId, uint8 entityType) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();

        if (entityType == ENTITY_MINER) {
            revert("IntentRegistryFacet: use MinerRegistryFacet.deregisterMiner for miners");
        } else if (entityType == ENTITY_COLLECTOR) {
            DiamondStorage.CollectorRecord storage record = ds.collectorRecords[registrationId];
            require(record.collector != address(0), "IntentRegistryFacet: collector not found");
            // Its registrant when someone else approved it (registerCollectorApproved),
            // or the owner. An owner-registered record names that owner as both,
            // so an owner replaced later keeps no power over it.
            require(
                (record.collector == principal && record.approvedBy != principal)
                    || principal == LibDiamond.contractOwner(),
                "IntentRegistryFacet: not admin"
            );
            require(record.active, "IntentRegistryFacet: already deregistered");
            record.active = false;
            ds.deregisteredCollectorIds.push(registrationId);
        } else if (entityType == ENTITY_WASM_AUTHOR) {
            DiamondStorage.WasmRecord storage record = ds.wasmRecords[registrationId];
            require(record.author != address(0), "IntentRegistryFacet: wasm not found");
            require(record.author == principal, "IntentRegistryFacet: not the registrant");
            require(record.active, "IntentRegistryFacet: already deregistered");
            record.active = false;
            ds.deregisteredWasmIds.push(registrationId);
            // Only a bond posted here, which LibMinerBond.total counts: releasing
            // a pre-August bondAmount took other bonds' USDC (audit D-R02).
            LibMinerBond.Layout storage b = LibMinerBond.layout();
            uint256 bond = b.adapterUsdc[registrationId];
            if (bond > 0) {
                b.adapterUsdc[registrationId] = 0;
                record.bondAmount = 0;
                emit EntityBondReleased(principal, bond, LibMinerBond.release(b, principal, bond));
            }
            // The dedup slot stays taken: the binary cannot be registered again.
        } else {
            revert("IntentRegistryFacet: invalid entity type");
        }

        emit EntityDeregistered(registrationId, principal, entityType);
    }
}
