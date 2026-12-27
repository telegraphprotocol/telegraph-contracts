// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibDiamond.sol";
import "./LibIntentCatalog.sol";

/// @title LibIntentLandingOps
/// @notice Writing an intent into the catalog: its description and spec, its
/// version, and the spec fingerprint index. Called from LibIntentSpecOps
/// (addIntent, registerIntent) and IntentCatalogFacet (indexIntents). A linked
/// library run through delegatecall, on the diamond's storage and with the
/// caller's msg.sender; split from LibIntentSpecOps so each deploys in one
/// transaction with room for a fix.
library LibIntentLandingOps {
    // Same signatures as the facets', so the logs are identical.
    event IntentAdded(string intent, string description, address indexed by);
    event IntentSpecSet(string intent, LibIntentCatalog.Spec spec);
    event IntentVersioned(bytes32 indexed id, string intent, uint32 version);

    /// @notice Appends a new intent, or replaces an existing one's description
    /// and spec (list and index untouched). Callers check who may do it.
    function land(string calldata intent, string calldata description, LibIntentCatalog.Spec calldata spec)
        external
    {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibIntentCatalog.Layout storage l = LibIntentCatalog.layout();
        bytes32 key = keccak256(bytes(intent));
        if (!ds.isCanonicalIntentSet[key]) {
            ds.isCanonicalIntentSet[key] = true;
            ds.canonicalIntentIndex[key] = ds.canonicalIntentList.length; // 0-based index of the element pushed below
            ds.canonicalIntentList.push(intent);
            LibIntentCatalog.countUnder(intent, true);
            l.version[key] = 1;
            emit IntentVersioned(key, intent, 1);
        } else if (!_unchanged(ds, l, key, description, spec)) {
            // An edit is the next version; the one it replaces stays readable.
            uint32 v = LibIntentCatalog.versionOf(l, key);
            l.specAt[key][v] = l.specs[key];
            l.descriptionAt[key][v] = ds.intentDescriptions[key];
            l.version[key] = v + 1;
            emit IntentVersioned(key, intent, v + 1);
        }
        ds.intentDescriptions[key] = description;
        _index(key, LibIntentCatalog.fingerprint(LibIntentCatalog.kindOf(intent), description, spec));
        emit IntentAdded(intent, description, msg.sender);
        if (LibIntentCatalog.kindOf(intent) != LibIntentCatalog.KIND_JUDGMENT) {
            LibIntentCatalog.store(LibIntentCatalog.layout().specs[key], spec);
            emit IntentSpecSet(intent, spec);
        }
    }

    /// True when the stored description and spec are exactly these, so that
    /// re-adding an intent unchanged (a catalog file run twice) starts no version.
    function _unchanged(
        DiamondStorage.AppStorage storage ds,
        LibIntentCatalog.Layout storage l,
        bytes32 key,
        string calldata description,
        LibIntentCatalog.Spec calldata spec
    ) private view returns (bool) {
        LibIntentCatalog.Spec memory cur = l.specs[key];
        return keccak256(bytes(ds.intentDescriptions[key])) == keccak256(bytes(description))
            && keccak256(abi.encode(cur)) == keccak256(abi.encode(spec));
    }

    /// @notice Admin: index existing intents' fingerprints, for a diamond that
    /// was upgraded to registerIntent with intents already in its catalog.
    /// The first intent to hold a fingerprint keeps it. Safe to run twice.
    function indexIntents(string[] calldata intents) external {
        LibDiamond.enforceIsContractOwner();
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        for (uint256 i = 0; i < intents.length; i++) {
            bytes32 key = keccak256(bytes(intents[i]));
            require(ds.isCanonicalIntentSet[key], "MinerRegistryFacet: intent not present");
            LibIntentCatalog.countUnder(intents[i], true); // the backfill on a diamond older than intentsUnder
            _index(
                key,
                LibIntentCatalog.fingerprint(
                    LibIntentCatalog.kindOf(intents[i]), ds.intentDescriptions[key], LibIntentCatalog.layout().specs[key]
                )
            );
        }
    }

    /// Records which intent holds `fp`, dropping the one it held before. An
    /// admin-added intent that copies another keeps the first holder.
    function _index(bytes32 key, bytes32 fp) private {
        LibIntentCatalog.Layout storage l = LibIntentCatalog.layout();
        bytes32 old = l.specOf[key];
        if (old != bytes32(0) && l.specOwner[old] == key) delete l.specOwner[old];
        if (l.specOwner[fp] == bytes32(0)) l.specOwner[fp] = key;
        l.specOf[key] = fp;
    }
}
