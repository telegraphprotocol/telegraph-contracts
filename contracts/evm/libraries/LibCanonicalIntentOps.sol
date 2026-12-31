// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibRegistrationAuth.sol";
import "./LibIntentCatalog.sol";
import "./LibIntentRemoval.sol";
import "./LibDiamond.sol";

/// @title LibCanonicalIntentOps
/// @notice The bodies of MinerRegistryFacet's intent catalog writes: prefixes,
/// removing an intent, the registration approver, and intentKind. Adding an intent (it
/// carries a spec) is LibIntentSpecOps, proposals LibIntentProposalOps. See LibIntentCatalog for the model. A linked library
/// run by the facet through delegatecall, on the diamond's storage and with
/// the caller's msg.sender, exactly as the facet's own code did; separate only
/// so the facet deploys in one transaction under EIP-7825.
library LibCanonicalIntentOps {
    // Same signatures as MinerRegistryFacet's, so the logs are identical.
    event IntentRemoved(string intent, address indexed by);
    event RegistrationApproverSet(address approver);
    event PrefixAdded(string prefix, uint8 kind, address indexed by);
    event PrefixRemoved(string prefix, address indexed by);
    event MinerBondReleased(address indexed miner, uint256 usdc, uint64 unlockAt);
    event IntentKindSet(string intent, uint8 oldKind, uint8 kind, address indexed by);

    /// @notice intentKind: LibIntentCatalog.kindOf.
    function intentKind(string calldata intent) external view returns (uint8) {
        return LibIntentCatalog.kindOf(intent);
    }

    // ── Prefixes (admin) ─────────────────────────────────────────────────────

    function addPrefix(string calldata prefix, uint8 kind) external {
        _onlyAdmin();
        _addPrefix(prefix, kind);
    }

    /// @notice Seed prefixes in one batch (genesis). Also turns on the rule
    /// that a miner may only declare canonical intents.
    function addPrefixes(string[] calldata prefixes, uint8[] calldata kinds) external {
        _onlyAdmin();
        require(prefixes.length == kinds.length, "IntentCatalog: length mismatch");
        for (uint256 i = 0; i < prefixes.length; i++) {
            _addPrefix(prefixes[i], kinds[i]);
        }
        DiamondStorage.getStorage().canonicalIntentsSeeded = true;
    }

    /// @notice Refused while any canonical intent extends the prefix.
    function removePrefix(string calldata prefix) external {
        _onlyAdmin();
        LibIntentCatalog.Layout storage l = LibIntentCatalog.layout();
        bytes32 key = keccak256(bytes(prefix));
        require(l.prefixes[key].kind != 0, "IntentCatalog: not a prefix");
        require(!_hasIntentUnder(prefix), "IntentCatalog: prefix has intents");
        uint256 idx = l.prefixes[key].index;
        uint256 last = l.prefixList.length - 1;
        if (idx != last) {
            l.prefixList[idx] = l.prefixList[last];
            l.prefixes[keccak256(bytes(l.prefixList[idx]))].index = idx;
        }
        l.prefixList.pop();
        delete l.prefixes[key];
        emit PrefixRemoved(prefix, msg.sender);
    }

    /// @notice Set each listed intent's own kind, overriding its prefix's
    /// for that intent only. A changed intent's spec is cleared (a spec fits
    /// one kind), so a deterministic or hybrid one needs a new spec through
    /// addIntent. An intent already at its kind is skipped.
    function setIntentKinds(string[] calldata intents, uint8[] calldata kinds) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();
        require(intents.length == kinds.length, "IntentCatalog: length mismatch");
        LibIntentCatalog.Layout storage l = LibIntentCatalog.layout();
        for (uint256 i = 0; i < intents.length; i++) {
            require(
                kinds[i] >= LibIntentCatalog.KIND_DETERMINISTIC && kinds[i] <= LibIntentCatalog.KIND_JUDGMENT,
                "IntentCatalog: bad kind"
            );
            bytes32 key = keccak256(bytes(intents[i]));
            require(ds.isCanonicalIntentSet[key], "MinerRegistryFacet: intent not present");
            uint8 old = LibIntentCatalog.kindOf(intents[i]);
            if (old == kinds[i]) continue;
            l.intentKinds[key] = kinds[i];
            delete l.specs[key];
            emit IntentKindSet(intents[i], old, kinds[i], msg.sender);
        }
    }

    // ── Intents (admin) ──────────────────────────────────────────────────────

    /// @notice Removes an intent. The bond its creator posted with
    /// registerIntent, if any, is released to them (withdrawMinerBond after
    /// the release delay). A name not in the catalog is only blocked.
    function removeIntent(string calldata intent) external {
        _onlyAdmin();
        bytes32 key = keccak256(bytes(intent));
        // A creator retiring first must not leave the name free to register again.
        if (DiamondStorage.getStorage().isCanonicalIntentSet[key]) LibIntentRemoval.remove(intent);
        else emit IntentRemoved(intent, msg.sender);
        // Only a governance removal blocks registerIntent; a creator's retire does not.
        LibRegistrationAuth.layout().removedIntents[key] = true;
    }

    // ── Collector approvals (LibRegistrationAuth) ────────────────────────────

    /// @notice The address whose approvals let others add curated
    /// registrations (zero: none). Approvals are checked against the current
    /// approver, so a new one voids every unused one the old approver signed;
    /// setting the same key again revives its unexpired approvals.
    function setRegistrationApprover(address approver) external {
        LibDiamond.enforceIsContractOwner();
        LibRegistrationAuth.layout().approver = approver;
        emit RegistrationApproverSet(approver);
    }

    /// @notice The emergency stop for signed approvals: zero the approver.
    function disableRegistrationApprovals() external {
        LibDiamond.enforceIsContractOwner();
        LibRegistrationAuth.layout().approver = address(0);
        emit RegistrationApproverSet(address(0));
    }

    // ── Internals ────────────────────────────────────────────────────────────

    function _onlyAdmin() private view {
        LibDiamond.enforceIsContractOwner();
    }

    function _addPrefix(string calldata prefix, uint8 kind) private {
        require(bytes(prefix).length > 0, "IntentCatalog: empty prefix");
        require(
            kind >= LibIntentCatalog.KIND_DETERMINISTIC && kind <= LibIntentCatalog.KIND_JUDGMENT,
            "IntentCatalog: bad kind"
        );
        bytes32 key = keccak256(bytes(prefix));
        LibIntentCatalog.Layout storage l = LibIntentCatalog.layout();
        require(l.prefixes[key].kind == 0, "IntentCatalog: prefix exists");
        require(!DiamondStorage.getStorage().isCanonicalIntentSet[key], "IntentCatalog: name is an intent");
        // A new prefix under existing intents would change their kind.
        require(!_hasIntentUnder(prefix), "IntentCatalog: intents already extend it");
        l.prefixes[key] = LibIntentCatalog.Prefix({kind: kind, index: l.prefixList.length});
        l.prefixList.push(prefix);
        emit PrefixAdded(prefix, kind, msg.sender);
    }

    function _hasIntentUnder(string calldata prefix) private view returns (bool) {
        return LibIntentCatalog.layout().intentsUnder[keccak256(bytes(prefix))] != 0;
    }
}
