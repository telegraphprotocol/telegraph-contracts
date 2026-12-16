// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./LibDiamond.sol";
import "./DiamondStorage.sol";
import "./LibIntentCatalog.sol";

/// @title LibIntentStatusOps
/// @notice The bodies of IntentCatalogFacet's intent status switches:
/// suspend/resume and the bootstrap evaluator. A linked library run through
/// delegatecall, on the diamond's storage and with the caller's msg.sender;
/// apart from the facet only so it deploys in one transaction under EIP-7825.
library LibIntentStatusOps {
    // Same signatures as IntentCatalogFacet's, so the logs are identical.
    event IntentSuspended(bytes32 indexed id, string intent, address indexed by);
    event IntentResumed(bytes32 indexed id, string intent, address indexed by);
    event BootstrapEvaluatorApproved(bytes32 indexed id, string intent, address indexed by);
    event BootstrapEvaluatorRevoked(bytes32 indexed id, string intent, address indexed by);

    function suspendIntent(string calldata intent) external {
        bytes32 key = _adminIntent(intent);
        LibIntentCatalog.Layout storage l = LibIntentCatalog.layout();
        require(!l.suspended[key], "IntentCatalog: already suspended");
        l.suspended[key] = true;
        emit IntentSuspended(key, intent, msg.sender);
    }

    function approveBootstrapEvaluator(string calldata intent) external {
        bytes32 key = _adminIntent(intent);
        LibIntentCatalog.Layout storage l = LibIntentCatalog.layout();
        require(!l.bootstrapEvaluator[key], "IntentCatalog: already approved");
        l.bootstrapEvaluator[key] = true;
        emit BootstrapEvaluatorApproved(key, intent, msg.sender);
    }

    function revokeBootstrapEvaluator(string calldata intent) external {
        bytes32 key = _adminIntent(intent);
        LibIntentCatalog.Layout storage l = LibIntentCatalog.layout();
        require(l.bootstrapEvaluator[key], "IntentCatalog: not approved");
        delete l.bootstrapEvaluator[key];
        emit BootstrapEvaluatorRevoked(key, intent, msg.sender);
    }

    function resumeIntent(string calldata intent) external {
        bytes32 key = _adminIntent(intent);
        LibIntentCatalog.Layout storage l = LibIntentCatalog.layout();
        require(l.suspended[key], "IntentCatalog: not suspended");
        delete l.suspended[key];
        emit IntentResumed(key, intent, msg.sender);
    }

    /// The owner only, and the intent must exist.
    function _adminIntent(string calldata intent) private view returns (bytes32 key) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();
        key = keccak256(bytes(intent));
        require(ds.isCanonicalIntentSet[key], "IntentCatalog: no such intent");
    }
}
