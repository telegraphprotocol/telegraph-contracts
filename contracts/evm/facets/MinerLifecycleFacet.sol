// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/DiamondStorage.sol";
import "../libraries/LibMinerIndex.sol";
import "../libraries/LibMinerRegistryOps.sol";
import "../libraries/LibMinerRelayOps.sol";
import "../libraries/LibRegistrationAuth.sol";

/**
 * @title MinerLifecycleFacet
 * @notice A miner's registration id is for life: its owner brings an ended
 *         id back (reregisterMiner) and hands an ended id to another wallet in
 *         two steps (offerMiner, acceptMiner). updateMiner keeps the id too
 *         (MinerRegistryFacet). Ids still come only from the counter and are
 *         never reused. Split from MinerRegistryFacet to fit EIP-7825.
 *
 * Only an ended id moves: a miner's bond is one per wallet, so an active id's
 * bond cannot follow it. Deregister, offer, accept, then the new owner
 * re-registers and posts its own bond.
 */
contract MinerLifecycleFacet {
    /// Same declarations as MinerRegistryFacet's; reregisterMiner emits them.
    event MinerRegistered(
        uint256 indexed registrationId,
        address indexed miner,
        string yamlUrl,
        bytes32 yamlHash,
        address feeAddress,
        uint256 minPriceUsdc,
        string[] supportedIntents
    );
    event IntentRegistered(
        uint256 indexed registrationId,
        address indexed registrant,
        uint8 entityType,
        bytes32 intentId,
        string contentUrl,
        bytes32 contentHash
    );
    event MinerBondSet(uint256 indexed registrationId, address indexed miner, uint256 usd, uint256 usdc);
    event MinerBondReleased(address indexed miner, uint256 usdc, uint64 unlockAt);

    /// The owner offered its ended id to `to`; `to` 0: the offer was withdrawn.
    event MinerTransferOffered(uint256 indexed registrationId, address indexed from, address indexed to);
    /// `to` accepted: it owns the id from now on.
    event MinerTransferred(uint256 indexed registrationId, address indexed from, address indexed to);

    /// OpenZeppelin ECDSA's errors, from LibMinerRelayOps (reregisterMinerFor).
    error ECDSAInvalidSignature();
    error ECDSAInvalidSignatureLength(uint256 length);
    error ECDSAInvalidSignatureS(bytes32 s);

    /// @notice Bring the caller's ended registration back on the same id. Same
    ///         fields, checks, bond and events as registerMiner.
    function reregisterMiner(
        uint256 registrationId,
        string calldata yamlUrl,
        bytes32 yamlHash,
        address feeAddress,
        uint256 minPriceUsdc,
        string[] calldata supportedIntents
    ) external {
        LibRegistrationAuth.requireMigrationClosed();
        DiamondStorage.getStorage().sigNonces[msg.sender]++; // a held relayed signature can't undo this
        LibMinerRegistryOps.reregister(msg.sender, registrationId, yamlUrl, yamlHash, feeAddress, minPriceUsdc, supportedIntents);
    }

    /// @notice reregisterMiner on behalf of `miner`, who signed every argument
    ///         (EIP-712 ReregisterMiner). The bond is paid by `miner`, at most maxBond.
    function reregisterMinerFor(
        address miner,
        uint256 registrationId,
        string calldata yamlUrl,
        bytes32 yamlHash,
        address feeAddress,
        uint256 minPriceUsdc,
        string[] calldata supportedIntents,
        uint256 maxBond,
        uint256 deadline,
        bytes calldata signature
    ) external {
        LibRegistrationAuth.requireMigrationClosed();
        LibMinerRelayOps.reregisterFor(
            miner, registrationId, yamlUrl, yamlHash, feeAddress, minPriceUsdc, supportedIntents, maxBond, deadline, signature
        );
    }

    /// @notice Offer the caller's ended registration to `to`, who takes it with
    ///         acceptMiner. One offer at a time; a new one replaces it, 0 withdraws it.
    function offerMiner(uint256 registrationId, address to) external {
        DiamondStorage.MinerRecord storage r = DiamondStorage.getStorage().minerRecords[registrationId];
        require(r.miner != address(0), "MinerRegistryFacet: not found");
        require(r.miner == msg.sender, "MinerRegistryFacet: not the registrant");
        require(!r.active, "MinerRegistryFacet: still active");
        require(to != msg.sender, "MinerRegistryFacet: offer to self");
        LibMinerIndex.layout().offer[registrationId] = to;
        emit MinerTransferOffered(registrationId, msg.sender, to);
    }

    /// @notice Take a registration offered to the caller. From here the id pays
    ///         the caller: feeAddress becomes the caller and the payout redirect
    ///         is cleared, so unclaimed earnings follow the id (claim before offering).
    function acceptMiner(uint256 registrationId) external {
        mapping(uint256 => address) storage offer = LibMinerIndex.layout().offer;
        require(offer[registrationId] == msg.sender, "MinerRegistryFacet: no offer");
        delete offer[registrationId];
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        DiamondStorage.MinerRecord storage r = ds.minerRecords[registrationId];
        address from = r.miner;
        r.miner = msg.sender;
        r.feeAddress = msg.sender;
        delete ds.minerPayoutAddress[bytes32(registrationId)];
        emit MinerTransferred(registrationId, from, msg.sender);
    }

    /// @notice The wallet a registration is offered to, 0 for none.
    function minerOffer(uint256 registrationId) external view returns (address) {
        return LibMinerIndex.layout().offer[registrationId];
    }
}
