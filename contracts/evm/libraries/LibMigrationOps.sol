// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibDiamond.sol";
import "./LibRegistrationAuth.sol";
import "./LibMinerRegistryOps.sol";

/// @title LibMigrationOps
/// @notice The migration import (MinerRegistryFacet.importMiners,
/// closeMigration): an admin copies miner registrations from another
/// deployment, each for its original owner and under its original id, until
/// the migration is closed for good.
/// Each copy goes through the usual registration path, checks and events. Its
/// bond is paid by the admin and belongs to the owner (testnet move, Umar
/// 2026-10-19): the owner pays nothing, and ending or shrinking the copy
/// releases the MACHINA to the owner. It is then an ordinary registration its
/// owner can update or end, and nothing here can stop the owner registering
/// anything itself. The admin must hold the MACHINA and approve the diamond.
/// See LibRegistrationAuth.
///
/// A linked library run through delegatecall on the diamond's storage with the
/// caller's msg.sender; separate only so every piece deploys in one
/// transaction under EIP-7825.
library LibMigrationOps {
    // Same signature as MinerRegistryFacet's, so the logs are identical.
    event MigrationClosed();

    /// One miner registration copied from another deployment.
    struct MinerImport {
        uint256 registrationId; // its id there; 0 takes the next free id
        address miner; // its owner there, and here
        string yamlUrl;
        bytes32 yamlHash;
        address feeAddress;
        uint256 minPriceUsdc;
        string[] supportedIntents;
    }

    /// @notice importMiners: ids ascending and above every miner id issued
    /// here. Two copies with the same owner and YAML hash must go in
    /// different blocks (intentId = H(owner || yamlHash || block)).
    function importMiners(MinerImport[] calldata miners) external {
        _onlyAdminWhileOpen();
        for (uint256 i = 0; i < miners.length; i++) {
            MinerImport calldata m = miners[i];
            require(m.miner != address(0), "zero owner");
            LibMinerRegistryOps.registerNew(
                m.miner,
                m.yamlUrl,
                m.yamlHash,
                m.feeAddress,
                m.minPriceUsdc,
                m.supportedIntents,
                m.registrationId,
                msg.sender
            );
        }
    }

    /// @notice closeMigration: ends importMiners for good.
    function closeMigration() external {
        _onlyAdminWhileOpen();
        LibRegistrationAuth.layout().migrationClosed = true;
        emit MigrationClosed();
    }

    function _onlyAdminWhileOpen() private view {
        LibDiamond.enforceIsContractOwner();
        LibRegistrationAuth.requireMigrationOpen();
    }
}
