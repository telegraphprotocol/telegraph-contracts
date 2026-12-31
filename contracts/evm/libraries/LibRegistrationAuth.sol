// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./LibMetaTx.sol";
import "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

/// @title LibRegistrationAuth
/// @notice The two ways a registration can be made without the usual rules,
/// and what keeps each one from being abused.
///
/// Pipeline approvals. Canonical intents and collectors are curated: only an
/// admin could add them, so the admin paid every transaction. Now the
/// registration approver (an address the admin sets; the review pipeline's
/// key) signs an approval for one registrant and one exact registration, and
/// the registrant sends it and pays the gas. An approval is EIP-712 over this
/// diamond on this chain, names its registrant (nobody else can use it, so a
/// front-runner cannot take the registration over), covers every field, has a
/// deadline, and is used once. Approvals are not nonced: the pipeline approves
/// many registrants at once and they submit in any order. Approvals count
/// only while their signer is the approver: a new approver voids every unused
/// approval the old one signed, and zero pauses them all. Setting the same key
/// again revives its unexpired ones, so deadlines stay short (the signing
/// script's default is a day).
///
/// Migration import. An admin may copy miners from another deployment with
/// their original owners and registration ids, until the
/// migration is closed, which is for good. Nobody pays a bond for a copy (bonds
/// start when the migration closes) and its owner keeps full control: the copy
/// is an ordinary registration it can update or end, and an import cannot stop
/// it registering anything itself.
///
/// Own diamond storage slot. Append-only once deployed.
library LibRegistrationAuth {
    bytes32 internal constant POSITION = keccak256("telegraph.registrationauth.v1");

    struct Layout {
        /// Signs pipeline approvals. Zero: approvals are off.
        address approver;
        /// Approval digests already used.
        mapping(bytes32 => bool) used;
        /// Set once by closeMigration: importMiners is over.
        bool migrationClosed;
        /// Canonical intents governance removed (appended). Only governance
        /// adds one back, never an approval (audit D-R05).
        mapping(bytes32 => bool) removedIntents;
    }

    function layout() internal pure returns (Layout storage l) {
        bytes32 slot = POSITION;
        assembly {
            l.slot := slot
        }
    }

    /// @dev Checks the approver signed `structHash` (which must name
    /// msg.sender as its registrant) and that it is live and unused, then
    /// marks it used. Returns the approver.
    function consume(bytes32 structHash, uint256 deadline, bytes memory signature) internal returns (address approver) {
        Layout storage l = layout();
        approver = l.approver;
        require(approver != address(0), "approvals off");
        require(block.timestamp <= deadline, "approval expired");
        bytes32 d = LibMetaTx.digest(structHash);
        require(!l.used[d], "approval already used");
        require(ECDSA.recover(d, signature) == approver, "not approved");
        l.used[d] = true;
    }

    function requireMigrationOpen() internal view {
        require(!layout().migrationClosed, "migration closed");
    }

    /// Public miner registration waits for the migration to close: while it is
    /// open, a copy of a source miner's YAML could take the id its import needs
    /// and the node identity its owner holds (audit D-R01).
    function requireMigrationClosed() internal view {
        require(layout().migrationClosed, "registration opens when the migration closes");
    }
}
