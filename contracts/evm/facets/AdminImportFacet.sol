// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/DiamondStorage.sol";
import "../libraries/LibDiamond.sol";
import "../libraries/LibMinerBond.sol";
import "../libraries/LibEntityRegistryOps.sol";
import "../libraries/LibMigrationOps.sol";
import "../libraries/LibMinerRegistryOps.sol";
import "../libraries/LibEscrow.sol";
import "../libraries/LibRegistrationAuth.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title AdminImportFacet
/// @notice The owner copies WASM and miner registrations from another
/// deployment under new ids, until it closes this import (one way). It does
/// not depend on the miner migration (importMiners, closeMigration).
///
/// Each copy runs the public registration's own library code
/// (LibEntityRegistryOps.registerWasm, LibMinerRegistryOps.registerNew), so the
/// checks, storage writes and events are the same, with the author or owner
/// kept. While the migration is open no bond is taken and the copy stays
/// bond-free; after it closes the admin pays each bond, which belongs to the
/// registrant: deregistering releases it to them.
///
/// forceSetUSDCToken switches the USDC token while USDC is owed, which
/// setUSDCToken refuses (one-off: Sepolia back to the mintable mock USDC).
contract AdminImportFacet {
    bytes32 internal constant POSITION = keccak256("telegraph.adminimport.v1");

    /// Own diamond storage slot. Append-only once deployed.
    struct Layout {
        bool closed; // set once by closeAdminImport
    }

    /// One WASM registration copied from another deployment.
    struct WasmImport {
        address author;
        bytes32 wasmHash;
        string wasmUrl;
        string intent;
        address feeAddress;
        string wasmRunnableUrl;
    }

    // Same signature as IntentRegistryFacet's; `from` is the payer, the owner.
    event EntityBondPosted(address indexed from, uint256 indexed registrationId, uint256 usdc);
    event AdminImportClosed();
    // Same signature as LedgerFacet's.
    event USDCTokenSet(address indexed oldToken, address indexed newToken);

    /// @notice Registers each WASM for its author at the next free id. After
    /// the migration closes the admin pays the adapter bond for all of them, in
    /// one USDC transfer; before that there is none.
    function importWasms(WasmImport[] calldata wasms) external {
        _onlyOwnerWhileOpen();
        LibMinerBond.Layout storage b = LibMinerBond.layout();
        uint64 set = b.adapterUsd;
        uint64 usd = _migrationOpen() ? 0 : set;
        // registerWasm takes the bond from the author: none for these calls,
        // the admin posts any below. Nothing outside the diamond runs meanwhile.
        b.adapterUsd = 0;
        for (uint256 i = 0; i < wasms.length; i++) {
            WasmImport calldata w = wasms[i];
            require(w.author != address(0), "zero author");
            uint256 id = LibEntityRegistryOps.registerWasm(
                w.author, w.wasmHash, w.wasmUrl, w.intent, w.feeAddress, w.wasmRunnableUrl
            );
            // The writes registerWasm makes for a bond.
            if (usd > 0) {
                DiamondStorage.getStorage().wasmRecords[id].bondAmount = usd;
                b.adapterUsdc[id] = usd;
                emit EntityBondPosted(msg.sender, id, usd);
            }
        }
        b.adapterUsd = set;
        LibMinerBond.post(b, msg.sender, uint256(usd) * wasms.length);
    }

    /// @notice importMiners without the migration switch: works whether or
    /// not the migration is closed. Each miner takes the next free id
    /// (registrationId must be 0).
    function importMinersAdmin(LibMigrationOps.MinerImport[] calldata miners) external {
        _onlyOwnerWhileOpen();
        address payer = _migrationOpen() ? address(0) : msg.sender;
        for (uint256 i = 0; i < miners.length; i++) {
            LibMigrationOps.MinerImport calldata m = miners[i];
            require(m.miner != address(0), "zero owner");
            require(m.registrationId == 0, "new ids only");
            LibMinerRegistryOps.registerNew(
                m.miner, m.yamlUrl, m.yamlHash, m.feeAddress, m.minPriceUsdc, m.supportedIntents, 0, payer
            );
        }
    }

    /// @notice setUSDCToken without its "nothing owed" guard. The diamond
    /// must already hold `token` for everything it owes; the old token is
    /// then owed nothing and rescueERC20 can return it.
    function forceSetUSDCToken(address token) external {
        _onlyOwnerWhileOpen();
        require(token != address(0), "zero address");
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        require(
            IERC20(token).balanceOf(address(this)) >= LibEscrow.usdcObligations(ds), "new token short of what is owed"
        );
        address old = ds.usdcToken;
        ds.usdcToken = token;
        emit USDCTokenSet(old, token);
    }

    /// @notice Ends the imports and the token switch for good.
    function closeAdminImport() external {
        _onlyOwnerWhileOpen();
        _layout().closed = true;
        emit AdminImportClosed();
    }

    function adminImportOpen() external view returns (bool) {
        return !_layout().closed;
    }

    function _migrationOpen() private view returns (bool) {
        return !LibRegistrationAuth.layout().migrationClosed;
    }

    function _onlyOwnerWhileOpen() private view {
        LibDiamond.enforceIsContractOwner();
        require(!_layout().closed, "admin import closed");
    }

    function _layout() private pure returns (Layout storage l) {
        bytes32 position = POSITION;
        assembly {
            l.slot := position
        }
    }
}
