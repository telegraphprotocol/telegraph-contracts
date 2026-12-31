// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibMinerBondOps.sol";
import "./LibParams.sol";
import "./LibIntentCatalog.sol";
import "./LibMinerIndex.sol";

/// @title LibMinerRegistryOps
/// @notice The bodies of MinerRegistryFacet's registration paths: register,
/// update (in place), deregister, re-register (MinerLifecycleFacet) and
/// requalify a miner, and move its bond. LibMinerRelayOps verifies
/// the relayed (`*For`) signatures and then calls in here. A linked library run by the
/// facet through delegatecall, on the diamond's storage and with the caller's
/// msg.sender, exactly as the facet's own code did; separate only so the facet
/// deploys in one transaction under EIP-7825. The facet's design notes apply
/// unchanged.
library LibMinerRegistryOps {
    /// Same value as MinerRegistryFacet's public constant.
    uint8 internal constant ENTITY_MINER = 0;

    // Same signatures as MinerRegistryFacet's (and IIntentEvents'), so the logs
    // are identical.
    event MinerRegistered(
        uint256 indexed registrationId,
        address indexed miner,
        string yamlUrl,
        bytes32 yamlHash,
        address feeAddress,
        uint256 minPriceUsdc,
        string[] supportedIntents
    );
    event MinerDeregistered(uint256 indexed registrationId, address indexed miner);
    event MinerUpdated(uint256 indexed oldRegistrationId, uint256 indexed newRegistrationId, address indexed miner);
    event IntentRegistered(
        uint256 indexed registrationId,
        address indexed registrant,
        uint8 entityType,
        bytes32 intentId,
        string contentUrl,
        bytes32 contentHash
    );
    event MinerRequalified(uint256 indexed registrationId, address indexed miner, string intent);

    /// @notice A new registration for `miner`, with its bond (registerMiner,
    /// registerMinerFor once the signature checks out), paid by `bondPayer`:
    /// the miner itself, or for an import the admin, in the miner's name. Zero:
    /// an import while the migration is open, bond-free for the registration's
    /// life. An import may pass the original id; otherwise `id` is 0, the next id.
    function registerNew(
        address miner,
        string calldata yamlUrl,
        bytes32 yamlHash,
        address feeAddress,
        uint256 minPriceUsdc,
        string[] calldata supportedIntents,
        uint256 id,
        address bondPayer
    ) external returns (uint256 registrationId) {
        registrationId = _register(miner, yamlUrl, yamlHash, feeAddress, minPriceUsdc, supportedIntents, id);
        if (bondPayer == address(0)) LibMinerBond.layout().bondFree[registrationId] = true;
        else LibMinerBondOps.rebond(miner, bondPayer, 0, registrationId, supportedIntents.length);
    }

    /// @notice Rewrite `miner`'s active registration `oldRegistrationId` in
    /// place; the id stays (updateMiner). Its bond follows the new intents.
    function update(
        address miner,
        uint256 oldRegistrationId,
        string calldata yamlUrl,
        bytes32 yamlHash,
        address feeAddress,
        uint256 minPriceUsdc,
        string[] calldata supportedIntents
    ) external returns (uint256 newRegistrationId) {
        require(_owned(miner, oldRegistrationId).active, "MinerRegistryFacet: already deregistered");
        newRegistrationId = oldRegistrationId;
        _write(miner, oldRegistrationId, yamlUrl, yamlHash, feeAddress, minPriceUsdc, supportedIntents);
        if (!LibMinerBond.layout().bondFree[oldRegistrationId]) {
            LibMinerBondOps.rebond(miner, miner, oldRegistrationId, oldRegistrationId, supportedIntents.length);
        }
        emit MinerUpdated(oldRegistrationId, oldRegistrationId, miner);
    }

    /// @notice Bring `miner`'s ended registration `registrationId` back on the
    /// same id, with a bond as a new registration (reregisterMiner, and
    /// reregisterMinerFor once the signature checks out). Drops a pending offer.
    function reregister(
        address miner,
        uint256 registrationId,
        string calldata yamlUrl,
        bytes32 yamlHash,
        address feeAddress,
        uint256 minPriceUsdc,
        string[] calldata supportedIntents
    ) external {
        require(!_owned(miner, registrationId).active, "MinerRegistryFacet: still active");
        delete LibMinerIndex.layout().offer[registrationId];
        delete LibMinerBond.layout().bondFree[registrationId];
        _write(miner, registrationId, yamlUrl, yamlHash, feeAddress, minPriceUsdc, supportedIntents);
        LibMinerBondOps.rebond(miner, miner, 0, registrationId, supportedIntents.length);
    }

    /// @notice End `miner`'s registration and release its bond
    /// (deregisterMiner, deregisterMinerFor).
    function deregisterAndRelease(address miner, uint256 registrationId) external {
        _deregister(miner, registrationId);
        LibMinerBondOps.rebond(miner, miner, registrationId, 0, 0);
    }

    /// @notice requalifyMiner: `miner` owns active `registrationId`, which
    /// declares `intent`. Emits only; no state is kept.
    function requalify(address miner, uint256 registrationId, string calldata intent) external {
        DiamondStorage.MinerRecord storage r = DiamondStorage.getStorage().minerRecords[registrationId];
        require(r.miner == miner, "MinerRegistryFacet: not the owner");
        require(r.active, "MinerRegistryFacet: registration not active");
        bytes32 want = keccak256(bytes(intent));
        for (uint256 i = 0; i < r.supportedIntents.length; i++) {
            if (keccak256(bytes(r.supportedIntents[i])) == want) {
                emit MinerRequalified(registrationId, miner, intent);
                return;
            }
        }
        revert("MinerRegistryFacet: intent not declared");
    }

    /// @dev `id` 0 takes the next id; an import passes the original one.
    function _register(
        address miner,
        string calldata yamlUrl,
        bytes32 yamlHash,
        address feeAddress,
        uint256 minPriceUsdc,
        string[] calldata supportedIntents,
        uint256 id
    ) private returns (uint256 registrationId) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        if (id == 0) {
            registrationId = ++ds.minerCounter;
        } else {
            require(id > ds.minerCounter, "MinerRegistryFacet: id taken");
            registrationId = ds.minerCounter = id;
        }
        _write(miner, registrationId, yamlUrl, yamlHash, feeAddress, minPriceUsdc, supportedIntents);
    }

    /// @dev Checks the fields and (re)writes record `id` for `miner`, active,
    /// with a fresh intentId; emits the registration events.
    function _write(
        address miner,
        uint256 id,
        string calldata yamlUrl,
        bytes32 yamlHash,
        address feeAddress,
        uint256 minPriceUsdc,
        string[] calldata supportedIntents
    ) private {
        require(bytes(yamlUrl).length > 0, "MinerRegistryFacet: empty URL");
        require(yamlHash != bytes32(0), "MinerRegistryFacet: empty hash");
        require(feeAddress != address(0), "MinerRegistryFacet: zero fee address");
        require(minPriceUsdc >= LibParams.minerMinPriceUsdc(), "MinerRegistryFacet: below min floor");
        require(minPriceUsdc <= 1_000_000, "MinerRegistryFacet: price too high");
        require(supportedIntents.length > 0, "MinerRegistryFacet: no intents");

        // ── Enforce subset: every supportedIntent must be canonical ──
        // Covers registerMiner, updateMiner and reregisterMiner (all route through here).
        // Skipped until the genesis seed has run, so initial deploy scripts that
        // register miners before seeding don't get falsely rejected.
        // Each intent once: the bond is priced on the count of unique intents.
        // ponytail: pairwise check, O(n²); storing the strings caps n first.
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        bytes32[] memory keys = new bytes32[](supportedIntents.length);
        for (uint256 i = 0; i < supportedIntents.length; i++) {
            bytes32 key = keccak256(bytes(supportedIntents[i]));
            // A prefix names a family, not something a miner answers.
            require(!LibIntentCatalog.isPrefix(key), "MinerRegistryFacet: a prefix is not an intent");
            if (ds.canonicalIntentsSeeded) {
                require(ds.isCanonicalIntentSet[key], "MinerRegistryFacet: unsupported intent");
            }
            for (uint256 j = 0; j < i; j++) {
                require(keys[j] != key, "MinerRegistryFacet: duplicate intent");
            }
            keys[i] = key;
        }

        bytes32 intentId = keccak256(abi.encodePacked(miner, yamlHash, block.number));

        mapping(bytes32 => uint256) storage byIntentId = LibMinerIndex.layout().byIntentId;
        bytes32 prevKey = ds.minerRecords[id].intentId;
        if (byIntentId[prevKey] == id) delete byIntentId[prevKey]; // another id may hold the key now (Talha #527)
        require(byIntentId[intentId] == 0, "MinerRegistryFacet: duplicate intentId");
        byIntentId[intentId] = id;

        require(minPriceUsdc <= type(uint96).max, "MinerRegistryFacet: price too high");
        uint96 was = ds.minerRecords[id].minPriceUsdc;
        if (was != 0 && minPriceUsdc > was) {
            // Raises inside one cancel window keep the lowest price before them, so a second
            // raise cannot lift it; a job unresolved past that window its agent may cancel.
            LibMinerIndex.PriceRaise storage r = LibMinerIndex.layout().raised[id];
            if (block.timestamp >= uint256(r.at) + LibParams.jobCancelDelay() || r.before > was) r.before = was;
            r.at = uint40(block.timestamp);
        }
        ds.minerRecords[id] = DiamondStorage.MinerRecord({
            miner: miner,
            active: true,
            yamlUrl: yamlUrl,
            yamlHash: yamlHash,
            intentId: intentId,
            feeAddress: feeAddress,
            minPriceUsdc: uint96(minPriceUsdc),
            supportedIntents: supportedIntents
        });

        emit MinerRegistered(id, miner, yamlUrl, yamlHash, feeAddress, minPriceUsdc, supportedIntents);
        emit IntentRegistered(id, miner, ENTITY_MINER, intentId, yamlUrl, yamlHash);
    }

    /// @dev Record `id`, which must exist and belong to `miner`.
    function _owned(address miner, uint256 id) private view returns (DiamondStorage.MinerRecord storage r) {
        r = DiamondStorage.getStorage().minerRecords[id];
        require(r.miner != address(0), "MinerRegistryFacet: not found");
        require(r.miner == miner, "MinerRegistryFacet: not the registrant");
    }

    function _deregister(address miner, uint256 registrationId) private {
        DiamondStorage.MinerRecord storage record = _owned(miner, registrationId);
        require(record.active, "MinerRegistryFacet: already deregistered");

        record.active = false;
        mapping(bytes32 => uint256) storage byIntentId = LibMinerIndex.layout().byIntentId;
        if (byIntentId[record.intentId] == registrationId) delete byIntentId[record.intentId];
        DiamondStorage.getStorage().deregisteredIds.push(registrationId);

        emit MinerDeregistered(registrationId, miner);
    }
}
