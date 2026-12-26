// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibDiamond.sol";
import "./LibIntentCatalog.sol";
import "./LibMinerBond.sol";
import "./LibIntentRemoval.sol";
import "./LibIntentLandingOps.sol";
import "./LibRegistrationAuth.sol";

/// @title LibIntentSpecOps
/// @notice The bodies of IntentCatalogFacet's addIntent and registerIntent: an
/// intent with its description and spec, added or edited by the admin (an
/// approved proposal lands here too), or registered by anyone with a bond and
/// no approval. See LibIntentCatalog for the model. A linked library run
/// through delegatecall, on the diamond's storage and with the caller's
/// msg.sender; split from LibCanonicalIntentOps only so each deploys in one
/// transaction under EIP-7825. The catalog write itself is LibIntentLandingOps.
library LibIntentSpecOps {
    // Same signature as the facet's, so the logs are identical.
    event IntentCreated(bytes32 indexed id, string intent, address indexed creator, uint256 bond);
    event MinerBondReleased(address indexed miner, uint256 usdc, uint64 unlockAt);

    /// @notice Add an intent, or edit an existing one (description and spec).
    /// Also how an approved proposal lands (IntentCatalogFacet.approveIntent);
    /// a batch is the facet calling this once per intent.
    /// @dev Upsert: a new intent is appended; an existing one has its
    /// description and spec replaced (list and index untouched). Either way
    /// IntentAdded fires, and IntentSpecSet for a non-judgment intent.
    function addIntent(string calldata intent, string calldata description, LibIntentCatalog.Spec calldata spec)
        external
    {
        _onlyAdmin();
        LibIntentCatalog.checkIntent(intent, description, spec);
        LibIntentLandingOps.land(intent, description, spec); // the admin is never refused as a duplicate
        bytes32 key = keccak256(bytes(intent));
        delete LibRegistrationAuth.layout().removedIntents[key];
        // The admin's version is the admin's: its creator can no longer retire it.
        LibIntentCatalog.Layout storage l = LibIntentCatalog.layout();
        address creator = l.creator[key];
        if (creator != address(0)) {
            uint256 bond = l.creatorBond[key];
            delete l.creator[key];
            delete l.creatorBond[key];
            delete l.createdAt[key];
            // Logged as LibIntentRemoval.remove logs it, so indexers see the USDC to withdraw.
            if (bond != 0) emit MinerBondReleased(creator, bond, LibMinerBond.release(LibMinerBond.layout(), creator, bond));
        }
    }

    /// @notice Anyone registers a new intent under a registered prefix, with
    /// no approval. The caller posts the registerIntentUsd bond, held until
    /// the intent is removed. A name that is already an intent, or has a
    /// pending proposal, is refused: this never edits. So is the same question
    /// under a new name (same keys, template and format; see
    /// LibIntentCatalog.fingerprint). Returns the intent's id
    /// (keccak256 of its name), the key every catalog view uses.
    function registerIntent(string calldata intent, string calldata description, LibIntentCatalog.Spec calldata spec)
        external
        returns (bytes32 id)
    {
        id = keccak256(bytes(intent));
        LibIntentCatalog.Layout storage l = LibIntentCatalog.layout();
        require(!DiamondStorage.getStorage().isCanonicalIntentSet[id], "IntentCatalog: intent exists");
        require(l.proposals[id].proposer == address(0), "IntentCatalog: proposal pending");
        require(!LibRegistrationAuth.layout().removedIntents[id], "IntentCatalog: removed by governance");
        LibIntentCatalog.checkIntent(intent, description, spec);
        require(
            l.specOwner[LibIntentCatalog.fingerprint(LibIntentCatalog.kindOf(intent), description, spec)] == bytes32(0),
            "IntentCatalog: duplicate spec"
        );
        uint256 bond = LibMinerBond.post(LibMinerBond.layout(), msg.sender, l.registerIntentUsd);
        l.creator[id] = msg.sender;
        l.creatorBond[id] = bond;
        l.createdAt[id] = uint64(block.timestamp);
        LibIntentLandingOps.land(intent, description, spec);
        emit IntentCreated(id, intent, msg.sender, bond);
    }

    /// @notice The creator takes back an intent they registered, within
    /// RETIRE_WINDOW of registering it. It is removed as removeIntent would
    /// and their bond is released. After the window only the admin removes it.
    function retireIntent(string calldata intent) external {
        LibIntentCatalog.Layout storage l = LibIntentCatalog.layout();
        bytes32 key = keccak256(bytes(intent));
        require(l.creator[key] == msg.sender, "IntentCatalog: not your intent");
        require(!l.suspended[key], "IntentCatalog: suspended");
        require(block.timestamp <= uint256(l.createdAt[key]) + LibIntentCatalog.RETIRE_WINDOW, "IntentCatalog: retire window over");
        LibIntentRemoval.remove(intent);
    }

    function _onlyAdmin() private view {
        LibDiamond.enforceIsContractOwner();
    }
}
