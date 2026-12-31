// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/LibDiamond.sol";
import "../libraries/DiamondStorage.sol";
import "../libraries/LibIntentCatalog.sol";
import "../libraries/LibIntentSpecOps.sol";
import "../libraries/LibIntentLandingOps.sol";
import "../libraries/LibIntentProposalOps.sol";
import "../libraries/LibIntentStatusOps.sol";

/**
 * @title IntentCatalogFacet
 * @notice The intent catalog's spec-carrying calls: the admin adds and edits
 * intents, anyone registers one with a bond (no approval) or proposes one for
 * the admin to approve or reject, and the struct views. Prefixes and the rest
 * of the catalog stay on MinerRegistryFacet. Split from it only so each facet
 * deploys in one transaction under EIP-7825: the selectors, events and
 * storage (LibIntentCatalog) are the ones MinerRegistryFacet had.
 */
contract IntentCatalogFacet {
    // Same signatures as MinerRegistryFacet's and the libraries'.
    event IntentAdded(string intent, string description, address indexed by);
    event IntentSpecSet(string intent, LibIntentCatalog.Spec spec);

    /// @notice An intent was registered without approval, holding `bond` USDC.
    event IntentCreated(bytes32 indexed id, string intent, address indexed creator, uint256 bond);

    event IntentVersioned(bytes32 indexed id, string intent, uint32 version);

    /// @notice The admin suspended or resumed an intent: a suspended intent
    ///         takes no new routed requests, and its history stays.
    event IntentSuspended(bytes32 indexed id, string intent, address indexed by);
    event IntentResumed(bytes32 indexed id, string intent, address indexed by);

    /// @notice The admin approved (or withdrew) a bootstrap evaluator for an
    ///         intent that has no adapter yet.
    event BootstrapEvaluatorApproved(bytes32 indexed id, string intent, address indexed by);
    event BootstrapEvaluatorRevoked(bytes32 indexed id, string intent, address indexed by);

    event RegisterIntentUsdSet(uint64 registerIntentUsd);

    /// @notice A proposal was made or edited, holding `bond` USDC.
    event IntentProposed(
        string intent, address indexed proposer, string description, LibIntentCatalog.Spec spec, uint256 bond
    );

    /// @notice A proposal ended: 1 approved, 2 rejected, 3 withdrawn.
    event IntentProposalResolved(string intent, address indexed proposer, uint8 outcome, uint256 bondReturned);

    event IntentProposalParamsSet(uint64 proposalUsd, bool keepBondOnReject);
    event MinerBondReleased(address indexed miner, uint256 usdc, uint64 unlockAt);

    // ── Views ────────────────────────────────────────────────────────────────

    /// @notice A canonical intent's spec (empty for a judgment intent).
    function getIntentSpec(string calldata intent) external view returns (LibIntentCatalog.Spec memory) {
        return LibIntentCatalog.layout().specs[keccak256(bytes(intent))];
    }

    /// @notice A pending proposal (proposer zero: none).
    function getIntentProposal(string calldata intent) external view returns (LibIntentCatalog.Proposal memory) {
        return LibIntentCatalog.layout().proposals[keccak256(bytes(intent))];
    }

    function intentProposalParams() external view returns (uint64 proposalUsd, bool keepBondOnReject) {
        LibIntentCatalog.Layout storage l = LibIntentCatalog.layout();
        return (l.proposalUsd, l.keepBondOnReject);
    }

    /// @notice The registerIntent bond in USD (6 decimals; 0: none).
    function registerIntentUsd() external view returns (uint64) {
        return LibIntentCatalog.layout().registerIntentUsd;
    }

    /// @notice Who registered `intent` with registerIntent and the USDC held
    ///         for it (creator zero: admin-added, or not an intent).
    function getIntentCreator(string calldata intent) external view returns (address creator, uint256 bond) {
        LibIntentCatalog.Layout storage l = LibIntentCatalog.layout();
        bytes32 key = keccak256(bytes(intent));
        return (l.creator[key], l.creatorBond[key]);
    }

    /// @notice The fingerprint registerIntent compares: the same question has
    ///         the same one under any name. Check a spec before paying for it.
    function specFingerprint(string calldata intent, string calldata description, LibIntentCatalog.Spec calldata spec)
        external
        view
        returns (bytes32)
    {
        return LibIntentCatalog.fingerprint(LibIntentCatalog.kindOf(intent), description, spec);
    }

    /// @notice The intent id (keccak256 of its name) holding `fingerprint`
    ///         (zero: none).
    function intentWithSpec(bytes32 fingerprint) external view returns (bytes32) {
        return LibIntentCatalog.layout().specOwner[fingerprint];
    }

    function isIntentSuspended(string calldata intent) external view returns (bool) {
        return LibIntentCatalog.layout().suspended[keccak256(bytes(intent))];
    }

    function hasBootstrapEvaluator(string calldata intent) external view returns (bool) {
        return LibIntentCatalog.layout().bootstrapEvaluator[keccak256(bytes(intent))];
    }

    /// @notice An intent's current version (0: not an intent). A change to its
    ///         description or spec starts the next version; the earlier ones
    ///         stay readable below.
    function getIntentVersion(string calldata intent) external view returns (uint32) {
        bytes32 key = keccak256(bytes(intent));
        if (!DiamondStorage.getStorage().isCanonicalIntentSet[key]) return 0;
        return LibIntentCatalog.versionOf(LibIntentCatalog.layout(), key);
    }

    /// @notice The spec as it was in `version` (the current spec for the
    ///         current version).
    function getIntentSpecAt(string calldata intent, uint32 version)
        external
        view
        returns (LibIntentCatalog.Spec memory)
    {
        (LibIntentCatalog.Layout storage l, bytes32 key) = _versioned(intent, version);
        return version == LibIntentCatalog.versionOf(l, key) ? l.specs[key] : l.specAt[key][version];
    }

    /// @notice The description as it was in `version`.
    function getIntentDescriptionAt(string calldata intent, uint32 version) external view returns (string memory) {
        (LibIntentCatalog.Layout storage l, bytes32 key) = _versioned(intent, version);
        return version == LibIntentCatalog.versionOf(l, key)
            ? DiamondStorage.getStorage().intentDescriptions[key]
            : l.descriptionAt[key][version];
    }

    function _versioned(string calldata intent, uint32 version)
        private
        view
        returns (LibIntentCatalog.Layout storage l, bytes32 key)
    {
        key = keccak256(bytes(intent));
        require(DiamondStorage.getStorage().isCanonicalIntentSet[key], "IntentCatalog: no such intent");
        l = LibIntentCatalog.layout();
        require(version >= 1 && version <= LibIntentCatalog.versionOf(l, key), "IntentCatalog: no such version");
    }

    // ── Intents (admin) ──────────────────────────────────────────────────────

    /// @notice Add an intent, or edit an existing one's description and spec.
    ///         Admin only. The intent must extend a registered prefix.
    function addIntent(string calldata intent, string calldata description, LibIntentCatalog.Spec calldata spec)
        external
    {
        LibIntentSpecOps.addIntent(intent, description, spec);
    }

    /// @notice addIntent for many, paired by index. Admin only.
    function addIntents(
        string[] calldata intents,
        string[] calldata descriptions,
        LibIntentCatalog.Spec[] calldata specs
    ) external {
        // Owner first, as before the split (the per-intent check stays too).
        LibDiamond.enforceIsContractOwner();
        require(
            intents.length == descriptions.length && intents.length == specs.length, "IntentCatalog: length mismatch"
        );
        for (uint256 i = 0; i < intents.length; i++) {
            LibIntentSpecOps.addIntent(intents[i], descriptions[i], specs[i]);
        }
    }

    /// @notice Admin: index existing intents' fingerprints after upgrading a
    ///         diamond that already has intents (see registerIntent).
    function indexIntents(string[] calldata intents) external {
        LibIntentLandingOps.indexIntents(intents);
    }

    /// @notice Admin: stop routing new requests to an intent. Its rankings,
    ///         signals and versions stay; resumeIntent undoes it.
    function suspendIntent(string calldata intent) external {
        LibIntentStatusOps.suspendIntent(intent);
    }

    /// @notice Admin: let an intent count as evaluable before an adapter is
    ///         registered on its family (mainnet readiness MN-007). Withdrawn
    ///         with revokeBootstrapEvaluator, or when the intent is removed.
    function approveBootstrapEvaluator(string calldata intent) external {
        LibIntentStatusOps.approveBootstrapEvaluator(intent);
    }

    function revokeBootstrapEvaluator(string calldata intent) external {
        LibIntentStatusOps.revokeBootstrapEvaluator(intent);
    }

    function resumeIntent(string calldata intent) external {
        LibIntentStatusOps.resumeIntent(intent);
    }

    // ── Registration (anyone, no approval) ───────────────────────────────────

    /// @notice Register a new intent, with no approval. It must extend a
    ///         registered prefix (new prefixes stay admin-only) and is refused
    ///         if the name is already an intent, or the same question (same
    ///         keys, template and format) is held by another: this never edits
    ///         one. Posts
    ///         the registerIntentUsd bond in USDC, held until the intent is
    ///         removed. Returns the intent's id, keccak256 of its name.
    function registerIntent(string calldata intent, string calldata description, LibIntentCatalog.Spec calldata spec)
        external
        returns (bytes32)
    {
        return LibIntentSpecOps.registerIntent(intent, description, spec);
    }

    /// @notice Take back an intent you registered, within 7 days of
    ///         registering it. Removes it and releases your bond.
    function retireIntent(string calldata intent) external {
        LibIntentSpecOps.retireIntent(intent);
    }

    /// @notice The registerIntent bond in USD (6 decimals; 0: none), paid in
    ///         USDC. Admin only.
    function setRegisterIntentUsd(uint64 usd) external {
        LibDiamond.enforceIsContractOwner();
        LibIntentCatalog.layout().registerIntentUsd = usd;
        emit RegisterIntentUsdSet(usd);
    }

    /// @notice Register an intent the registration approver signed for the
    ///         caller (EIP-712 ApproveIntent over keccak256 of
    ///         abi.encode(intent, description, spec)). Adds it as approveIntent
    ///         does, rejecting any pending proposal for the name (bond
    ///         returned). No bond while the migration is open; after it, the
    ///         proposal bond is taken and released on the normal delay.
    function registerIntentApproved(
        string calldata intent,
        string calldata description,
        LibIntentCatalog.Spec calldata spec,
        uint256 deadline,
        bytes calldata approval
    ) external {
        LibIntentProposalOps.registerApproved(intent, description, spec, deadline, approval);
    }

    // ── Proposals ────────────────────────────────────────────────────────────

    /// @notice Propose an intent (anyone), posting the proposal bond. Calling
    ///         it again while pending edits the proposal (proposer only).
    function proposeIntent(string calldata intent, string calldata description, LibIntentCatalog.Spec calldata spec)
        external
    {
        LibIntentProposalOps.proposeIntent(intent, description, spec);
    }

    /// @notice Withdraw your pending proposal; its bond is returned.
    function withdrawProposal(string calldata intent) external {
        LibIntentProposalOps.withdrawProposal(intent);
    }

    /// @notice Approve a proposal with the description and spec given (the
    ///         proposed ones or edited); its bond is returned. Admin only.
    function approveIntent(string calldata intent, string calldata description, LibIntentCatalog.Spec calldata spec)
        external
    {
        (address proposer, uint256 bond) = LibIntentProposalOps.takeForApproval(intent);
        LibIntentSpecOps.addIntent(intent, description, spec);
        LibIntentProposalOps.finishApproval(intent, proposer, bond);
    }

    /// @notice Reject a proposal. Admin only. Its bond is returned, or with
    ///         keepBondOnReject added to the protocol fees (claimProtocolFees).
    function rejectIntent(string calldata intent) external {
        LibIntentProposalOps.rejectIntent(intent);
    }

    /// @notice The proposal bond (USD, 6 decimals; 0: none) and whether a
    ///         rejected proposal's bond is kept. Admin only.
    function setIntentProposalParams(uint64 proposalUsd, bool keepBondOnReject) external {
        LibIntentProposalOps.setIntentProposalParams(proposalUsd, keepBondOnReject);
    }
}
