// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/LibWasmIndex.sol";
import "../libraries/LibMinerIndex.sol";
import "../libraries/DiamondStorage.sol";
import "../libraries/LibMetaTx.sol";
import "../libraries/LibEntityRegistryOps.sol";
import "../libraries/LibEntityAdminOps.sol";
import "../libraries/LibEntityRelayOps.sol";
import "../libraries/LibEntityBondOps.sol";
import "../interfaces/IIntentEvents.sol";
import "../interfaces/IIntentRegistry.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/**
 * @title IntentRegistryFacet
 * @notice Unified on-chain registration for collectors and WASM script authors,
 *         plus a cross-entity intent lookup. Miner registration lives in
 *         MinerRegistryFacet (registerMiner / getMiner / minerCount) and emits
 *         the unified IntentRegistered event from there.
 *
 * Entity types:
 *   0 = MINER         (lives in MinerRegistryFacet; unified event also emitted)
 *   1 = COLLECTOR     (permissioned, onlyOwner)
 *   2 = WASM_AUTHOR   (permissionless; USD-fixed bond, see registerWasm)
 *
 * Material contributors post their own USD-fixed bond here (bondContributor);
 * the evaluation pipeline accepts uploads from bonded wallets.
 */
contract IntentRegistryFacet is IIntentEvents, IIntentRegistry {
    using DiamondStorage for DiamondStorage.AppStorage;

    // ── Constants ────────────────────────────────────────────────────────────
    uint8 public constant ENTITY_MINER = LibEntityRegistryOps.ENTITY_MINER;
    uint8 public constant ENTITY_COLLECTOR = LibEntityRegistryOps.ENTITY_COLLECTOR;
    uint8 public constant ENTITY_WASM_AUTHOR = LibEntityRegistryOps.ENTITY_WASM_AUTHOR;
    // Whitepaper 4.2's fixed 10,000 USDC WASM_BOND is gone: the adapter bond
    // is USD-fixed and paid in USDC (entityBonds).

    /// A bond posted (registration or contributor) and one released to `to`,
    /// withdrawable with MinerRegistryFacet.withdrawMinerBond from `unlockAt`.
    event EntityBondPosted(address indexed from, uint256 indexed registrationId, uint256 usdc);
    event EntityBondReleased(address indexed to, uint256 usdc, uint64 unlockAt);
    event EntityBondsSet(uint64 adapterUsd, uint64 contributorUsd);

    /// OpenZeppelin ECDSA's errors, which the relayed entry points revert with
    /// from LibEntityRelayOps. Declared here so they stay in this facet's ABI.
    error ECDSAInvalidSignature();
    error ECDSAInvalidSignatureLength(uint256 length);
    error ECDSAInvalidSignatureS(bytes32 s);

    // The bodies of the writes live in linked libraries (LibEntityRegistryOps,
    // LibEntityAdminOps, LibEntityRelayOps, LibEntityBondOps), run through delegatecall on this
    // diamond's storage, so the facet deploys in one transaction under
    // EIP-7825. Functions, events and storage are unchanged.

    // ── Collector Registration (permissioned) ────────────────────────────────

    /**
     * @notice Register a new collector. Only callable by admins.
     * @param yamlUrl    Off-chain URL where the collector YAML is hosted
     * @param yamlHash   sha256 of the raw YAML bytes
     * @param feeAddress Collector's USDC payout address
     * @return registrationId
     */
    function registerCollector(
        string calldata yamlUrl,
        bytes32 yamlHash,
        address feeAddress
    ) external returns (uint256 registrationId) {
        return LibEntityAdminOps.registerCollector(yamlUrl, yamlHash, feeAddress);
    }

    /**
     * @notice Register a collector the review pipeline approved. The caller
     *         owns the record and pays the gas.
     * @param approval EIP-712 signature by registrationApprover() over
     *        ApproveCollector(registrant = msg.sender, yamlUrl, yamlHash,
     *        feeAddress, deadline). Each approval works once, before its deadline.
     */
    function registerCollectorApproved(
        string calldata yamlUrl,
        bytes32 yamlHash,
        address feeAddress,
        uint256 deadline,
        bytes calldata approval
    ) external returns (uint256 registrationId) {
        return LibEntityAdminOps.registerCollectorApproved(yamlUrl, yamlHash, feeAddress, deadline, approval);
    }

    // ── WASM Script Author Registration (permissionless) ─────────────────────

    /**
     * @notice Register a new WASM scoring module for one canonical intent.
     *
     * @dev intentId is keccak256(bytes(intent)), so intentToEntities is a real
     *      index. It was previously keccak256(msg.sender, wasmHash,
     *      block.number) — a per-registration nonce, because registerWasm took
     *      no intent at all and the dashboard kept it client-side.
     *
     * @param wasmHash   keccak256 of the WASM binary
     * @param wasmUrl    IPFS/S3 URL to the binary
     * @param intent     Canonical intent name this module scores, e.g. "CHAT_COMPLETION"
     * @param feeAddress Author's USDC payout address (must be non-zero)
     * @return registrationId
     */
    function registerWasm(
        bytes32          wasmHash,
        string  calldata wasmUrl,
        string  calldata intent,
        address          feeAddress,
        string  calldata wasmRunnableUrl
    ) external returns (uint256 registrationId) {
        DiamondStorage.getStorage().sigNonces[msg.sender]++; // a held relayed signature can't redo this (audit L2)
        return LibEntityRegistryOps.registerWasm(msg.sender, wasmHash, wasmUrl, intent, feeAddress, wasmRunnableUrl);
    }

    // ---- Relayed entry points (EIP-712) --------------------------------------
    //
    // A WASM author signs; anyone relays and pays the gas. The record ends up
    // owned by the signer, exactly as if they had sent the transaction.
    //
    // This matters more for scoring modules than for miners: authors are often
    // individuals publishing one module, and requiring them to fund a wallet
    // with ETH before they can register is the single biggest drop-off in that
    // flow. See LibMetaTx for why this takes a signature and not a bare address.

    // The EIP-712 type hashes and checks live in LibEntityRelayOps.

    /// @notice The next meta-transaction nonce for `principal`.
    function metaTxNonce(address principal) external view returns (uint256) {
        return LibMetaTx.nonceOf(principal);
    }

    /**
     * @notice Register a WASM scoring module on behalf of `author`, who signed.
     * @param deadline  Unix seconds after which the signature is dead.
     * @param signature EIP-712 signature by `author` over RegisterWasm.
     */
    function registerWasmFor(
        address          author,
        bytes32          wasmHash,
        string  calldata wasmUrl,
        string  calldata intent,
        address          feeAddress,
        string  calldata wasmRunnableUrl,
        uint256          maxBond,
        uint256          deadline,
        bytes   calldata signature
    ) external returns (uint256 registrationId) {
        return LibEntityRelayOps.registerWasmFor(
            author, wasmHash, wasmUrl, intent, feeAddress, wasmRunnableUrl, maxBond, deadline, signature
        );
    }

    /**
     * @notice Deregister on behalf of `principal`, who signed.
     *
     * @dev Works for both entity types the signature can speak for, and the
     *      underlying authority check is unchanged: a WASM record still must
     *      belong to the signer, and a collector still requires the signer to be
     *      an admin. The signature establishes who is asking, never what they
     *      are allowed to do.
     */
    function deregisterEntityFor(
        address        principal,
        uint256        registrationId,
        uint8          entityType,
        uint256        deadline,
        bytes calldata signature
    ) external {
        LibEntityRelayOps.deregisterEntityFor(principal, registrationId, entityType, deadline, signature);
    }

    /**
     * @notice Register the single backup/fallback WASM module every intent
     *         without its own champion falls back to. Admin-only — that
     *         gating IS the anti-spam mechanism, so unlike registerWasm this
     *         takes no bond at all (there is nothing to protect against: an
     *         admin account is already trusted, not an adversarial
     *         permissionless registrant).
     *
     * @dev No intent parameter. Stored with intentId = bytes32(0) and
     *      intent = "" as the sentinel for "not bound to any intent" —
     *      mirrors scoring.DefaultIntentID (empty string) on the Go side.
     *      Deliberately does NOT push into intentToEntities / entityIntentId:
     *      those indexes are for per-intent lookups (getEntitiesForIntent),
     *      and a backup registration is not "for" any intent, polluting
     *      that index would make every intent's entity list appear to
     *      include a module that does not actually serve it.
     *
     * @param wasmHash  keccak256 of the WASM binary
     * @param wasmUrl   IPFS/S3 URL to the binary
     * @return registrationId
     */
    function registerBackupWasm(
        bytes32          wasmHash,
        string  calldata wasmUrl
    ) external returns (uint256 registrationId) {
        return LibEntityAdminOps.registerBackupWasm(wasmHash, wasmUrl);
    }

    // ── Deregistration ───────────────────────────────────────────────────────

    /**
     * @notice Deregister any entity by its registration ID and type.
     * WASM author: only the original registrant can call.
     * Collector: its registrant or an admin.
     * Miner: this facet is not authoritative for miners — use MinerRegistryFacet.deregisterMiner.
     */
    function deregisterEntity(uint256 registrationId, uint8 entityType) external {
        DiamondStorage.getStorage().sigNonces[msg.sender]++; // a held relayed signature can't undo this (audit L2)
        LibEntityRegistryOps.deregister(msg.sender, registrationId, entityType);
    }

    // ── Material contributor bond ────────────────────────────────────────────

    /// @notice Post the caller's contributor bond: the USD-fixed amount in
    /// USDC. The evaluation pipeline accepts eval
    /// material only from bonded wallets while a contributor bond is set.
    function bondContributor() external returns (uint256 usdc) {
        return LibEntityBondOps.bondContributor();
    }

    /// @notice Release the caller's contributor bond (the USDC posted),
    /// withdrawable after the release delay. The pipeline stops accepting the
    /// wallet's material.
    function unbondContributor() external {
        LibEntityBondOps.unbondContributor();
    }

    /// @notice USDC a contributor has bonded (0: none).
    function contributorBond(address contributor) external view returns (uint256) {
        return LibMinerBond.layout().contributorUsdc[contributor];
    }

    /// @notice Set the adapter and contributor bonds (USD, 6 decimals) for
    /// registrations and bonds made from now on. 0: none.
    function setEntityBonds(uint64 adapterUsd, uint64 contributorUsd) external {
        LibEntityBondOps.setEntityBonds(adapterUsd, contributorUsd);
    }

    /// @notice The adapter and contributor bonds: USD (6 decimals) and USDC
    /// now.
    function entityBonds()
        external
        view
        returns (uint64 adapterUsd, uint64 contributorUsd, uint256 adapterUsdc, uint256 contributorUsdc)
    {
        return LibEntityBondOps.entityBonds();
    }

    // ── View functions ───────────────────────────────────────────────────────

    /**
     * @notice Read a single entity record by registration ID and type.
     * For miners, returns zero/empty values; use MinerRegistryFacet.getMiner instead.
     */
    function getEntity(uint256 registrationId, uint8 entityType)
        external view returns (
            address registrant,
            bytes32 intentId,
            string memory contentUrl,
            bytes32 contentHash,
            bool active
        )
    {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();

        if (entityType == ENTITY_MINER) {
            revert("IntentRegistryFacet: use MinerRegistryFacet.getEntity for miners");
        } else if (entityType == ENTITY_COLLECTOR) {
            DiamondStorage.CollectorRecord storage r = ds.collectorRecords[registrationId];
            return (r.collector, r.intentId, r.yamlUrl, r.yamlHash, r.active);
        } else if (entityType == ENTITY_WASM_AUTHOR) {
            DiamondStorage.WasmRecord storage r = ds.wasmRecords[registrationId];
            return (r.author, r.intentId, r.wasmUrl, r.wasmHash, r.active);
        } else {
            revert("IntentRegistryFacet: invalid entity type");
        }
    }

    /**
     * @notice Returns the total number of registrations for a given entity type.
     */
    function entityCount(uint8 entityType) external view returns (uint256) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        if (entityType == ENTITY_MINER) {
            return ds.minerCounter;
        } else if (entityType == ENTITY_COLLECTOR) {
            return ds.collectorCounter;
        } else if (entityType == ENTITY_WASM_AUTHOR) {
            return ds.wasmCounter;
        }
        revert("IntentRegistryFacet: invalid entity type");
    }

    /**
     * @notice Returns the number of deregistered IDs for a given entity type.
     */
    function getDeregisteredIdCount(uint8 entityType) external view returns (uint256) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        if (entityType == ENTITY_MINER) {
            return ds.deregisteredIds.length;
        } else if (entityType == ENTITY_COLLECTOR) {
            return ds.deregisteredCollectorIds.length;
        } else if (entityType == ENTITY_WASM_AUTHOR) {
            return ds.deregisteredWasmIds.length;
        }
        revert("IntentRegistryFacet: invalid entity type");
    }

    /**
     * @notice Returns the deregistered registration ID at a given index.
     */
    function getDeregisteredIdAtIndex(uint8 entityType, uint256 index)
        external view returns (uint256)
    {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        if (entityType == ENTITY_MINER) {
            require(index < ds.deregisteredIds.length, "IntentRegistryFacet: index OOB");
            return ds.deregisteredIds[index];
        } else if (entityType == ENTITY_COLLECTOR) {
            require(index < ds.deregisteredCollectorIds.length, "IntentRegistryFacet: index OOB");
            return ds.deregisteredCollectorIds[index];
        } else if (entityType == ENTITY_WASM_AUTHOR) {
            require(index < ds.deregisteredWasmIds.length, "IntentRegistryFacet: index OOB");
            return ds.deregisteredWasmIds[index];
        }
        revert("IntentRegistryFacet: invalid entity type");
    }

    /**
     * @notice Returns all miner and WASM registration IDs associated with a given intent ID.
     *         Collectors are decoupled from intents and are never included here.
     */
    function getEntitiesForIntent(bytes32 intentId)
        external view returns (
            uint256[] memory minerIds,
            uint256[] memory wasmIds
        )
    {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        // Miners: a miner's intentId is its registration's own (LibMinerIndex).
        // WASMs: their own index (AUD-03), since their ids overlap miners'.
        uint256 minerId = LibMinerIndex.layout().byIntentId[intentId];
        uint256[] storage wasms = LibWasmIndex.layout().intentToWasms[intentId];

        uint256 wCount = 0;
        for (uint256 i = 0; i < wasms.length; i++) {
            if (ds.wasmRecords[wasms[i]].author != address(0)) wCount++;
        }

        minerIds = new uint256[](minerId == 0 ? 0 : 1);
        if (minerId != 0) minerIds[0] = minerId;
        wasmIds = new uint256[](wCount);

        uint256 wi = 0;
        for (uint256 i = 0; i < wasms.length; i++) {
            if (ds.wasmRecords[wasms[i]].author != address(0)) wasmIds[wi++] = wasms[i];
        }
    }

    /**
     * @notice Read a full Collector record by registration ID.
     */
    function getCollector(uint256 registrationId) external view returns (
        address collector,
        bytes32 intentId,
        string memory yamlUrl,
        bytes32 yamlHash,
        address feeAddress,
        bool active,
        address approvedBy
    ) {
        DiamondStorage.CollectorRecord storage r =
            DiamondStorage.getStorage().collectorRecords[registrationId];
        return (
            r.collector, r.intentId, r.yamlUrl, r.yamlHash,
            r.feeAddress, r.active, r.approvedBy
        );
    }

    /**
     * @notice Read a full WASM script author record by registration ID.
     *
     * @dev feeAddress is address(0) for any record written before it existed on
     *      the struct. That is reported as-is rather than substituted with
     *      `author`: a caller paying out needs to know the difference between
     *      "the author nominated this address" and "nobody ever set one".
     */
    function getWasm(uint256 registrationId) external view returns (
        address author,
        bytes32 intentId,
        bytes32 wasmHash,
        string memory wasmUrl,
        string memory intent,
        bool active,
        uint256 bondAmount,
        address feeAddress,
        string memory wasmRunnableUrl
    ) {
        DiamondStorage.WasmRecord storage r =
            DiamondStorage.getStorage().wasmRecords[registrationId];
        return (
            r.author, r.intentId, r.wasmHash, r.wasmUrl,
            r.intent, r.active, r.bondAmount, r.feeAddress, r.wasmRunnableUrl
        );
    }
}
