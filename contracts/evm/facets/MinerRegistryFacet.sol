// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/DiamondStorage.sol";
import "../libraries/LibMinerBond.sol";
import "../libraries/LibMinerRegistryOps.sol";
import "../libraries/LibMinerRelayOps.sol";
import "../libraries/LibMinerBondOps.sol";
import "../libraries/LibCanonicalIntentOps.sol";
import "../libraries/LibIntentCatalog.sol";
import "../libraries/LibRegistrationAuth.sol";
import "../libraries/LibMigrationOps.sol";
import "../libraries/LibParams.sol";
import "../interfaces/IIntentEvents.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/**
 * @title MinerRegistryFacet
 * @notice On-chain miner registration for Telegraph.
 *
 * Miners host their YAML at an off-chain URL (IPFS / S3 / Pinata) and call
 * registerMiner() with the URL + sha256 hash + whitepaper-mandated fields.
 * Telegraph nodes listen for MinerRegistered, fetch the YAML, verify the
 * hash, validate the schema, and hot-load it into the dispatcher after epoch
 * confirmation.
 *
 * Whitepaper §4.1 compliance:
 *   - supportedIntents: array of declared Intent IDs the Miner claims to serve
 *   - feeAddress:        Miner's USDC payout address
 *   - minPriceUsdc:      floor price in 6-decimal USDC (genesis minimum 0.01 = 10000)
 *   - intentId:          H(Registrant_Address || YAML_Schema_Hash || Block_Number)
 *   - Bond:              fixed in USD, paid in USDC (LibMinerBond)
 *
 * In addition to the legacy MinerRegistered event, registerMiner also emits
 * the unified IntentRegistered event so the listener can route all entity
 * types through a single event signature.
 *
 * Epoch catch-up: nodes use minerCounter (monotonic) and the
 * deregisteredIds index (append-only) to reconcile missed events without
 * replaying historical logs. An id there can be active again (reregisterMiner),
 * and in-place updates and transfers show only in events: read getMiner(id).
 *
 * It also holds the intent catalog (LibIntentCatalog): prefixes, intents and
 * their specs, and intent proposals.
 */
contract MinerRegistryFacet is IIntentEvents {
    using DiamondStorage for DiamondStorage.AppStorage;

    /// @notice The floor for a miner's minPriceUsdc, 6-decimal USDC: genesis
    /// 0.01 USDC (10,000), set by the admin since (LibParams). It was a public
    /// constant; the getter keeps its name and selector.
    function MIN_PRICE_USDC() external view returns (uint256) {
        return LibParams.minerMinPriceUsdc();
    }

    // Entity type constant for unified IntentRegistered (must match IntentRegistryFacet)
    uint8 public constant ENTITY_MINER = LibMinerRegistryOps.ENTITY_MINER;

    event MinerRegistered(
        uint256 indexed registrationId,
        address indexed miner,
        string  yamlUrl,
        bytes32 yamlHash,
        address feeAddress,
        uint256 minPriceUsdc,
        string[] supportedIntents
    );

    event MinerDeregistered(
        uint256 indexed registrationId,
        address indexed miner
    );

    /// @notice Emitted by updateMiner after it rewrote a registration in place;
    /// the two ids are equal (the id stays). The MinerRegistered earlier in
    /// the same transaction carries the new fields.
    event MinerUpdated(
        uint256 indexed oldRegistrationId,
        uint256 indexed newRegistrationId,
        address indexed miner
    );

    /// @notice Emitted when an intent becomes canonical (addIntent, addIntents,
    ///         approveIntent) AND when an existing one is edited (upsert, see
    ///         LibCanonicalIntentOps). The handling is the same either way:
    ///         upsert (intent, description) locally.
    event IntentAdded(string intent, string description, address indexed by);

    /// @notice Emitted when a canonical intent is removed by governance.
    ///         Miners already registered with this intent are NOT auto-deregistered;
    ///         the node layer is responsible for filtering stale intents at ingest.
    event IntentRemoved(string intent, address indexed by);

    /// @notice A prefix was registered (kind: 1 deterministic, 2 hybrid,
    ///         3 judgment) or removed.
    event PrefixAdded(string prefix, uint8 kind, address indexed by);
    event PrefixRemoved(string prefix, address indexed by);

    /// @notice An intent's own kind was set (setIntentKinds); its spec was cleared.
    event IntentKindSet(string intent, uint8 oldKind, uint8 kind, address indexed by);

    /// @notice A deterministic or hybrid intent's spec was set, right after
    ///         its IntentAdded. Nodes store it in intent_specs.
    event IntentSpecSet(string intent, LibIntentCatalog.Spec spec);

    /// @notice A proposal was made or edited, holding `bond` USDC.
    event IntentProposed(
        string intent, address indexed proposer, string description, LibIntentCatalog.Spec spec, uint256 bond
    );

    /// @notice A proposal ended: 1 approved, 2 rejected, 3 withdrawn.
    event IntentProposalResolved(string intent, address indexed proposer, uint8 outcome, uint256 bondReturned);

    event IntentProposalParamsSet(uint64 proposalUsd, bool keepBondOnReject);

    /// OpenZeppelin ECDSA's errors, which the relayed entry points revert with
    /// from LibMinerRelayOps. Declared here so they stay in this facet's ABI.
    error ECDSAInvalidSignature();
    error ECDSAInvalidSignatureLength(uint256 length);
    error ECDSAInvalidSignatureS(bytes32 s);

    /// A miner's bond after a change to `registrationId`: the USD it covers
    /// and the USDC held, for all the miner's bonded registrations.
    event MinerBondSet(uint256 indexed registrationId, address indexed miner, uint256 usd, uint256 usdc);
    /// USDC released to `miner`, withdrawable from `unlockAt`.
    event MinerBondReleased(address indexed miner, uint256 usdc, uint64 unlockAt);
    event MinerBondWithdrawn(address indexed miner, uint256 usdc);
    event MinerBondParamsSet(LibMinerBond.Params params);

    /// The registration approver changed (setRegistrationApprover).
    event RegistrationApproverSet(address approver);
    /// importMiners is closed for good.
    event MigrationClosed();

    /**
     * @notice Register a new miner on-chain.
     * @param yamlUrl           Off-chain URL where the YAML is hosted
     * @param yamlHash          sha256 of the raw YAML bytes
     * @param feeAddress        Miner's USDC payout address (must be non-zero)
     * @param minPriceUsdc      Floor price in 6-decimal USDC (>= 0.01)
     * @param supportedIntents  Declared Intent IDs this Miner claims to serve (non-empty)
     * @return registrationId   Monotonically increasing ID for this registration
     */
    function registerMiner(
        string   calldata yamlUrl,
        bytes32           yamlHash,
        address            feeAddress,
        uint256            minPriceUsdc,
        string[] calldata supportedIntents
    ) external returns (uint256 registrationId) {
        LibRegistrationAuth.requireMigrationClosed();
        DiamondStorage.getStorage().sigNonces[msg.sender]++; // a held relayed signature can't redo this (audit L2)
        registrationId = LibMinerRegistryOps.registerNew(msg.sender, yamlUrl, yamlHash, feeAddress, minPriceUsdc, supportedIntents, 0, msg.sender);
    }

    // ---- Relayed entry points (EIP-712) --------------------------------------
    //
    // Same registry, same rules, same events -- the only difference is where the
    // identity comes from. `registerMiner` is the miner; `registerMinerFor` is
    // whoever signed, and the sender is just paying gas.
    //
    // This is what lets a miner keep its registration under a cold wallet: sign
    // offline, hand the signature to any relayer, never expose a funded key.
    // See LibMetaTx for why a signature and not a plain address argument.

    // The EIP-712 type hashes and checks live in LibMinerRelayOps.

    // metaTxNonce lives on IntentRegistryFacet, not here. The two facets would
    // declare the same selector, and a diamond rejects a duplicate -- so only
    // one can ever be routed, and a copy here would be bytecode that no call
    // can reach. Both facets read the same sigNonces storage, so the single
    // IntentRegistryFacet.metaTxNonce answers for miner registration too.

    /**
     * @notice Register a miner on behalf of `miner`, who signed for it.
     *
     * @param miner     The principal. Ends up as the record's owner, exactly as
     *                  msg.sender would have.
     * @param maxBond   The most USDC the bond may take from `miner` (audit #17).
     * @param deadline  Unix seconds after which the signature is dead.
     * @param signature EIP-712 signature by `miner` over RegisterMiner.
     *
     * @dev Every argument below `miner` is inside the signed struct, so the
     *      relayer cannot alter the YAML, the payout address, the price floor or
     *      the intent list. It can only choose whether to submit at all.
     */
    function registerMinerFor(
        address           miner,
        string   calldata yamlUrl,
        bytes32           yamlHash,
        address           feeAddress,
        uint256           minPriceUsdc,
        string[] calldata supportedIntents,
        uint256           maxBond,
        uint256           deadline,
        bytes    calldata signature
    ) external returns (uint256 registrationId) {
        LibRegistrationAuth.requireMigrationClosed();
        // The signer pays the bond, not the relayer, and at most maxBond.
        registrationId = LibMinerRelayOps.registerFor(
            miner, yamlUrl, yamlHash, feeAddress, minPriceUsdc, supportedIntents, maxBond, deadline, signature
        );
    }

    /**
     * @notice Deregister on behalf of `miner`, who signed for it.
     * @dev Ownership is still enforced in LibMinerRegistryOps: the signature proves
     *      who is asking, and the record must actually belong to them.
     */
    function deregisterMinerFor(
        address        miner,
        uint256        registrationId,
        uint256        deadline,
        bytes calldata signature
    ) external {
        LibMinerRelayOps.deregisterFor(miner, registrationId, deadline, signature);
    }

    /**
     * @notice Deregister a miner. Only callable by its current owner.
     *         Its bond is released to the registrant (withdrawMinerBond).
     * @param registrationId ID returned by registerMiner
     */
    function deregisterMiner(uint256 registrationId) external {
        DiamondStorage.getStorage().sigNonces[msg.sender]++; // a held relayed signature can't undo this (audit L2)
        LibMinerRegistryOps.deregisterAndRelease(msg.sender, registrationId);
    }

    /// @notice A miner owner asked to be ranked again for `intent`. Nodes
    /// disqualify a miner off chain (2 epochs in a row without a usable
    /// answer) and clear it when they see this event. No state is kept here.
    event MinerRequalified(uint256 indexed registrationId, address indexed miner, string intent);

    /**
     * @notice Ask to be ranked again for `intent` after a node disqualified
     *         this registration for it. Only the registration's owner, only
     *         while it is active, only for an intent it declares.
     */
    function requalifyMiner(uint256 registrationId, string calldata intent) external {
        LibMinerRegistryOps.requalify(msg.sender, registrationId, intent);
    }

    /**
     * @notice Rewrite the caller's active registration in place: new YAML,
     *         fee address, price and intents, SAME registration id (returned).
     * @dev The id is for life: it survives updates, deregistration
     *      (MinerLifecycleFacet.reregisterMiner) and transfers (offerMiner).
     *      A new intentId (H(sender || yamlHash || block)) is issued. Emits
     *      MinerRegistered, IntentRegistered, MinerBondSet (MinerBondReleased
     *      when it shrinks), then MinerUpdated(id, id): old == new marks an
     *      in-place update. The bond follows the intents: more pay only the
     *      difference, fewer release USDC pro rata. A payout redirect
     *      (setMinerPayoutAddress) stays and still wins over feeAddress.
     *      Bumps the caller's metaTxNonce.
     */
    function updateMiner(
        uint256           oldRegistrationId,
        string   calldata yamlUrl,
        bytes32           yamlHash,
        address           feeAddress,
        uint256           minPriceUsdc,
        string[] calldata supportedIntents
    ) external returns (uint256 newRegistrationId) {
        LibRegistrationAuth.requireMigrationClosed();
        DiamondStorage.getStorage().sigNonces[msg.sender]++; // a held UpdateMiner signature can't roll this back
        newRegistrationId = LibMinerRegistryOps.update(
            msg.sender, oldRegistrationId, yamlUrl, yamlHash, feeAddress, minPriceUsdc, supportedIntents
        );
    }

    /**
     * @notice updateMiner on behalf of `miner`, who signed for it.
     * @dev Every argument below `miner` is inside the signed struct
     *      (UpdateMiner), and the registration must belong to `miner`. Same
     *      id, as updateMiner. A bond increase is paid by `miner`, not the relayer.
     */
    function updateMinerFor(
        address           miner,
        uint256           oldRegistrationId,
        string   calldata yamlUrl,
        bytes32           yamlHash,
        address           feeAddress,
        uint256           minPriceUsdc,
        string[] calldata supportedIntents,
        uint256           maxBond,
        uint256           deadline,
        bytes    calldata signature
    ) external returns (uint256 newRegistrationId) {
        LibRegistrationAuth.requireMigrationClosed();
        newRegistrationId = LibMinerRelayOps.updateFor(
            miner, oldRegistrationId, yamlUrl, yamlHash, feeAddress, minPriceUsdc, supportedIntents, maxBond, deadline, signature
        );
    }

    // ── Migration import (LibRegistrationAuth) ───────────────────────────────

    /**
     * @notice Copy miner registrations from another deployment: admin only,
     *         until closeMigration. Each keeps its owner and original id (pass
     *         them ascending, above minerCount(); id 0 takes the next one), goes
     *         through the usual checks and events. No bond is taken, and it
     *         stays bond-free until deregistered. The owner can update or end
     *         it like any registration of its own.
     * @dev Two copies with the same owner and YAML hash must go in different
     *      blocks: intentId = H(owner || yamlHash || block).
     */
    function importMiners(LibMigrationOps.MinerImport[] calldata miners) external {
        LibMigrationOps.importMiners(miners);
    }

    /// @notice End importMiners for good. Admin only.
    function closeMigration() external {
        LibMigrationOps.closeMigration();
    }

    function migrationOpen() external view returns (bool) {
        return !LibRegistrationAuth.layout().migrationClosed;
    }

    // ── Bond (LibMinerBond) ──────────────────────────────────────────────────

    /// @notice Withdraw the USDC released to the caller: bonds of
    /// registrations that ended or shrank, and returned proposal bonds.
    function withdrawMinerBond() external returns (uint256 amount) {
        amount = LibMinerBondOps.withdraw();
    }

    /// @notice Set the bond parameters. A miner's whole bond is repriced at
    /// them the next time it adds or replaces a registration; ending one only
    /// ever releases.
    /// All USD amounts zero: no bond.
    function setMinerBondParams(LibMinerBond.Params calldata p) external {
        LibMinerBondOps.setParams(p);
    }

    function minerBondParams() external view returns (LibMinerBond.Params memory) {
        return LibMinerBond.layout().params;
    }

    /// @notice The bond for `intentCount` unique intents now: USD (6 decimals)
    /// and USDC: the same number.
    function quoteMinerBond(uint256 intentCount) external view returns (uint256 usd, uint256 usdc) {
        return LibMinerBondOps.quote(intentCount);
    }

    /// @notice The bond behind a registration: its owner's one bond (the USD
    /// it covers and the USDC held) while the registration counts toward
    /// it, or a bond posted for this registration alone before the per-miner
    /// bond existed. (0, 0) for an ended registration.
    function minerBond(uint256 registrationId) external view returns (uint256 usd, uint256 usdc) {
        return LibMinerBondOps.bondOf(registrationId);
    }

    /// @notice A miner's one bond: the intents its bonded registrations
    /// declare in total, the USD that bond covers and the USDC held. A new
    /// registration of `n` intents costs quoteMinerBond(intents + n) − usd.
    function minerBondOf(address miner) external view returns (uint256 intents, uint256 usd, uint256 usdc) {
        LibMinerBond.Layout storage b = LibMinerBond.layout();
        return (b.minerIntents[miner], b.minerUsd[miner], b.minerUsdc[miner]);
    }

    /// @notice USDC released to `registrant` and not withdrawn, and when the
    /// last release opens. `unlockAt` is the still-locked part's time: USDC
    /// whose wait already ended is in `usdc` too and withdrawMinerBond pays it now.
    function releasedMinerBond(address registrant) external view returns (uint256 usdc, uint64 unlockAt) {
        LibMinerBond.Layout storage b = LibMinerBond.layout();
        return (b.released[registrant] + b.unlocked[registrant], b.unlockAt[registrant]);
    }

    /**
     * @notice Read a single miner record.
     */
    function getMiner(uint256 registrationId) external view returns (
        address miner,
        string memory yamlUrl,
        bytes32 yamlHash,
        bool active,
        bytes32 intentId,
        address feeAddress,
        uint256 minPriceUsdc,
        string[] memory supportedIntents
    ) {
        DiamondStorage.MinerRecord storage r =
            DiamondStorage.getStorage().minerRecords[registrationId];
        return (
            r.miner, r.yamlUrl, r.yamlHash, r.active,
            r.intentId, r.feeAddress, r.minPriceUsdc, r.supportedIntents
        );
    }

    /**
     * @notice The highest miner registration id issued (deregistered ones
     * included). An import keeps source ids, so after one ids can have gaps.
     */
    function minerCount() external view returns (uint256) {
        return DiamondStorage.getStorage().minerCounter;
    }

    // ── Deregistered index getters (epoch catch-up) ──

    function getDeregisteredIdCount() external view returns (uint256) {
        return DiamondStorage.getStorage().deregisteredIds.length;
    }

    function getDeregisteredIdAtIndex(uint256 index) external view returns (uint256) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        require(index < ds.deregisteredIds.length, "MinerRegistryFacet: index out of bounds");
        return ds.deregisteredIds[index];
    }

    // ── Intent catalog (LibIntentCatalog) ────────────────────────────────────
    // Source of truth for prefixes, canonical intents, their descriptions and
    // specs. Nodes read it at startup (getPrefixes,
    // getCanonicalIntentsWithDescriptions, getIntentSpec) and follow the
    // events after that, so changes propagate without a code upgrade. Genesis
    // seeds prefixes (addPrefixes); intents are proposed and approved, or
    // added by the admin.

    function getCanonicalIntents() external view returns (string[] memory) {
        return DiamondStorage.getStorage().canonicalIntentList;
    }

    /// @notice Returns the canonical intent list alongside each intent's
    ///         description, in the same order. Intended for a node's
    ///         one-time bootstrap fetch — the per-event path (IntentAdded)
    ///         carries its own description directly and doesn't need to call this.
    function getCanonicalIntentsWithDescriptions() external view returns (
        string[] memory intents,
        string[] memory descriptions
    ) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        intents = ds.canonicalIntentList;
        descriptions = new string[](intents.length);
        for (uint256 i = 0; i < intents.length; i++) {
            descriptions[i] = ds.intentDescriptions[keccak256(bytes(intents[i]))];
        }
    }

    /// @notice Returns the description for a single canonical intent (empty
    ///         string if unset or the intent isn't canonical).
    function getIntentDescription(string calldata intent) external view returns (string memory) {
        return DiamondStorage.getStorage().intentDescriptions[keccak256(bytes(intent))];
    }

    /// @notice Returns true if `intent` is in the canonical set.
    function isCanonicalIntent(string calldata intent) external view returns (bool) {
        return DiamondStorage.getStorage().isCanonicalIntentSet[keccak256(bytes(intent))];
    }

    /// @notice Returns the number of canonical intents.
    function canonicalIntentCount() external view returns (uint256) {
        return DiamondStorage.getStorage().canonicalIntentList.length;
    }

    /// @notice Every prefix with its kind (1 deterministic, 2 hybrid, 3 judgment).
    function getPrefixes() external view returns (string[] memory prefixes, uint8[] memory kinds) {
        LibIntentCatalog.Layout storage l = LibIntentCatalog.layout();
        prefixes = l.prefixList;
        kinds = new uint8[](prefixes.length);
        for (uint256 i = 0; i < prefixes.length; i++) {
            kinds[i] = l.prefixes[keccak256(bytes(prefixes[i]))].kind;
        }
    }

    /// @notice A prefix's kind, 0 when it is not a prefix.
    function prefixKind(string calldata prefix) external view returns (uint8) {
        return LibIntentCatalog.layout().prefixes[keccak256(bytes(prefix))].kind;
    }

    /// @notice An intent's kind: its own if set, else its longest registered prefix's, 0 for none.
    function intentKind(string calldata intent) external view returns (uint8) {
        return LibCanonicalIntentOps.intentKind(intent);
    }

    // getIntentSpec, getIntentProposal, intentProposalParams and the proposal
    // lifecycle are IntentCatalogFacet (split out to fit EIP-7825).

    /// @notice Register a prefix. Admin only.
    function addPrefix(string calldata prefix, uint8 kind) external {
        LibCanonicalIntentOps.addPrefix(prefix, kind);
    }

    /// @notice Register prefixes in one batch (genesis). Admin only.
    function addPrefixes(string[] calldata prefixes, uint8[] calldata kinds) external {
        LibCanonicalIntentOps.addPrefixes(prefixes, kinds);
    }

    /// @notice Remove a prefix no intent extends. Admin only.
    function removePrefix(string calldata prefix) external {
        LibCanonicalIntentOps.removePrefix(prefix);
    }

    /// @notice Set each listed intent's own kind; changed intents' specs are
    ///         cleared. Owner only.
    function setIntentKinds(string[] calldata intents, uint8[] calldata kinds) external {
        LibCanonicalIntentOps.setIntentKinds(intents, kinds);
    }

    // addIntent and addIntents (they take a Spec) are IntentCatalogFacet.

    /// @notice Remove a canonical intent and its spec. Admin only.
    /// @dev Removing an intent does NOT deregister miners that already declared it —
    ///      the node layer filters stale intents at ingest (FILTER policy). The
    ///      canonical set is the legal set; on-chain records may carry stale entries
    ///      until the miner updates. Also clears the stored description.
    function removeIntent(string calldata intent) external {
        LibCanonicalIntentOps.removeIntent(intent);
    }

    // ── Collector approvals (LibRegistrationAuth) ────────────────────────────

    /// @notice Set the registration approver (zero: approvals off). Owner only.
    function setRegistrationApprover(address approver) external {
        LibCanonicalIntentOps.setRegistrationApprover(approver);
    }

    /// @notice Turns signed approvals off (approver zero) without tier 1's
    ///         delay: tier 3's under the AccessManager.
    function disableRegistrationApprovals() external {
        LibCanonicalIntentOps.disableRegistrationApprovals();
    }

    function registrationApprover() external view returns (address) {
        return LibRegistrationAuth.layout().approver;
    }
}
