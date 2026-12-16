// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibRegistrationAuth.sol";
import "./LibIntentCatalog.sol";
import "./LibMinerBond.sol";

/// @title LibIntentRemoval
/// @notice Taking an intent out of the catalog, shared by the admin's
/// removeIntent (LibCanonicalIntentOps) and the creator's retireIntent
/// (LibIntentSpecOps). Linked, not inlined (copies put LibIntentSpecOps over
/// the EIP-7825 deploy limit): it runs through delegatecall on the diamond's
/// storage with the caller's msg.sender. Releases the bond the creator posted
/// with registerIntent, if any, and frees the intent's spec fingerprint.
library LibIntentRemoval {
    // Same signatures as MinerRegistryFacet's, so the logs are identical.
    event IntentRemoved(string intent, address indexed by);
    event MinerBondReleased(address indexed miner, uint256 usdc, uint64 unlockAt);

    function remove(string calldata intent) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        bytes32 key = keccak256(bytes(intent));
        require(ds.isCanonicalIntentSet[key], "MinerRegistryFacet: intent not present");
        uint256 idx = ds.canonicalIntentIndex[key];
        uint256 lastIdx = ds.canonicalIntentList.length - 1;
        if (idx != lastIdx) {
            ds.canonicalIntentList[idx] = ds.canonicalIntentList[lastIdx];
            // Reindex the swapped element.
            bytes32 swappedKey = keccak256(bytes(ds.canonicalIntentList[idx]));
            ds.canonicalIntentIndex[swappedKey] = idx;
        }
        ds.canonicalIntentList.pop();
        delete ds.isCanonicalIntentSet[key];
        delete ds.canonicalIntentIndex[key];
        delete ds.intentDescriptions[key];
        LibIntentCatalog.Layout storage l = LibIntentCatalog.layout();
        delete l.specs[key];
        // Re-added later, it starts from its prefix's kind again.
        delete l.intentKinds[key];
        address creator = l.creator[key];
        uint256 bond = l.creatorBond[key];
        delete l.creator[key];
        delete l.creatorBond[key];
        delete l.createdAt[key];
        delete l.suspended[key];
        delete l.bootstrapEvaluator[key];
        delete l.version[key]; // archived versions stay in storage; a new life starts again at 1
        bytes32 fp = l.specOf[key];
        if (l.specOwner[fp] == key) delete l.specOwner[fp];
        delete l.specOf[key];
        if (bond != 0) {
            emit MinerBondReleased(creator, bond, LibMinerBond.release(LibMinerBond.layout(), creator, bond));
        }
        LibRegistrationAuth.layout().removedIntents[key] = true;
        emit IntentRemoved(intent, msg.sender);
    }
}
