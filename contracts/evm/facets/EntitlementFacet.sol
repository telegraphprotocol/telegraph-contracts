// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/DiamondStorage.sol";
import "../libraries/LibEntitlement.sol";
import "../libraries/LibRevenue.sol";
import "../libraries/LibMinerPayout.sol";
import "../libraries/LibGasRefund.sol";
import "../libraries/LibEntitlementPublishOps.sol";
import "../libraries/LibLedger.sol";
import "../libraries/LibDiamond.sol";
import "../libraries/LibRootAttest.sol";
import "../libraries/LibSettlementPace.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";

/// @title EntitlementFacet
/// @notice Cumulative Miner and Evaluator entitlement roots and the USDC claims
/// against them. The validator's share needs no root: it is owed to the Treasury
/// as it is split (LibRevenue, TreasuryFacet.claimProtocolFees).
///
/// ── How a root becomes claimable ────────────────────────────────────────────
///
/// 1. The node builds the roots and hashes them, with their totals, into a
///    Protocol_State_Root (LibEntitlement.protocolStateRoot).
/// 2. It settles the epoch with that hash as submitEpoch's `merkleRoot`.
/// 3. Anyone then calls publishEntitlementRoots with the preimage. It is
///    accepted only if it hashes to that settled root, is newer than the roots
///    already live, never lowers a lifetime total, and never commits more USDC
///    than was split to that class. After the activation delay anyone calls
///    activateEntitlementRoots; until then an owner may veto that epoch.
///
/// Claims prove against the newest published roots. Each pays
/// lifetime - withdrawn, so a participant who skips claiming for months is made
/// whole by one claim.
///
/// ── What the contract checks, and what it cannot ────────────────────────────
///
/// It cannot iterate the leaves, so it cannot check that each participant's
/// amount is right: that is what the veto window is for. It does check every
/// aggregate that bounds a wrong root: miner leaves plus their Treasury share <=
/// USDC split to miners, the same for evaluators, and no class can ever pay out
/// more than its committed total.
contract EntitlementFacet {
    using SafeERC20 for IERC20;

    event EntitlementRootsPublished(
        uint256 indexed epochId, bytes32 protocolStateRoot, LibEntitlement.Roots roots, uint256 toTreasury
    );
    event EntitlementRootsProposed(uint256 indexed epochId, bytes32 protocolStateRoot, uint64 activatesAt);
    event EntitlementRootsVetoed(uint256 indexed epochId);
    event EntitlementActivationDelaySet(uint64 delay);
    event MinerEntitlementClaimed(uint256 indexed registrationId, address indexed payout, uint256 amount, uint256 lifetime);
    event EvaluatorEntitlementClaimed(address indexed recipient, uint256 amount, uint256 lifetime);

    // ── Publishing ───────────────────────────────────────────────────────────
    //
    // propose → (activation delay) → activate. The delay is the bootstrap
    // safeguard for the one thing the aggregate checks cannot catch: a single
    // compromised node key settling hash-valid roots that pay the attacker.
    // Every proposal is visible for `activationDelay` before it can pay
    // anyone, and an owner can veto it by epoch in that window.
    //
    // Each epoch's clock starts when it is first proposed and never moves, so
    // proposing epoch after epoch (the node does, every epoch) never delays
    // the older proposals: the newest proposal old enough is activated, and
    // live roots trail settlement by about one delay. With a delay of 0 (dev
    // diamonds) proposing activates at once.

    /// @notice Propose a settled epoch's entitlement roots.
    /// @dev Permissionless: the preimage must hash to the Protocol_State_Root
    /// already settled, so the caller chooses nothing.
    function publishEntitlementRoots(uint256 epochId, LibEntitlement.Roots calldata r) external {
        uint256 startGas = gasleft();
        LibEntitlementPublishOps.propose(epochId, r);
        LibGasRefund.refund(startGas); // the node key's gas, from the Gas Subsidy Pool
    }

    /// @notice Make a proposal claimable once its delay has passed.
    /// Permissionless; the roots are re-supplied and re-checked against the
    /// roots live now.
    function activateEntitlementRoots(uint256 epochId, LibEntitlement.Roots calldata r) external {
        uint256 startGas = gasleft();
        LibEntitlementPublishOps.activate(epochId, r);
        LibGasRefund.refund(startGas); // the node key's gas, from the Gas Subsidy Pool
    }

    /// @notice Owner veto of an epoch's roots. They can never be activated;
    /// a later epoch's roots supersede them.
    function vetoEntitlementRoots(uint256 epochId) external {
        LibDiamond.enforceIsContractOwner();
        LibEntitlement.layout().vetoed[epochId] = true;
        emit EntitlementRootsVetoed(epochId);
        LibLedger.vetoNewer(LibEpochMeta.stateSequence(epochId));
    }

    event EntitlementRootsVetoedThrough(uint256 stateSequence);

    /// @notice Owner veto of every epoch settled at or before `stateSequence`,
    /// in one call (audit F-06): a stolen node key can settle and propose many
    /// epochs, each on its own clock. Roots already live are not undone; the
    /// next honest epoch's cumulative roots supersede everything vetoed.
    function vetoEntitlementRootsThrough(uint256 stateSequence) external {
        LibDiamond.enforceIsContractOwner();
        LibEntitlement.Layout storage e = LibEntitlement.layout();
        require(stateSequence > e.vetoedThroughSequence, "already vetoed through");
        uint256 latest = DiamondStorage.getStorage().stateSequence;
        // Never past what settled: one wrong number would veto every future root.
        require(stateSequence <= latest, "not settled yet");
        // A veto that reaches a pending root reaches every newer one (LibLedger.vetoNewer).
        if (stateSequence > LibLedger.layout().activeSeq && stateSequence < latest) stateSequence = latest;
        e.vetoedThroughSequence = stateSequence;
        emit EntitlementRootsVetoedThrough(stateSequence);
    }

    event RootsVerifiedThrough(uint256 stateSequence, address by);

    /// @notice The guardian (watcher) vouches for every root settled at or
    /// before `stateSequence` after rebuilding it; only then may they activate
    /// (LibRootAttest). An offline watcher leaves roots pending.
    function attestRootsThrough(uint256 stateSequence) external {
        require(msg.sender == LibLedger.layout().guardian, "not the guardian");
        _verify(stateSequence);
    }

    /// @notice The owner's recovery (tier 2): the same, after reviewing the
    /// accounting while the watcher could not.
    function approveRootsThrough(uint256 stateSequence) external {
        LibDiamond.enforceIsContractOwner();
        _verify(stateSequence);
    }

    function rootsVerifiedThrough() external view returns (uint256) {
        return LibRootAttest.layout().verifiedThrough;
    }

    function _verify(uint256 s) private {
        LibRootAttest.Layout storage a = LibRootAttest.layout();
        require(s > a.verifiedThrough, "already verified through");
        // Only what settled: never a blank approval of future roots.
        require(s <= DiamondStorage.getStorage().stateSequence, "not settled yet");
        a.verifiedThrough = uint64(s);
        emit RootsVerifiedThrough(s, msg.sender);
    }

    /// @notice Seconds between proposing roots and their becoming claimable.
    function setEntitlementActivationDelay(uint64 delay) external {
        LibDiamond.enforceIsContractOwner();
        require(delay <= 7 days, "delay too long");
        // Off the test chains the owner always gets a veto window (Talha 11-04 #6).
        require(
            delay >= 6 hours || block.chainid == 31337 || block.chainid == 11155111 || block.chainid == 84532,
            "delay under 6 hours off the test chains"
        );
        LibLedger.requireRingFits(delay, LibSettlementPace.layout().minSpacing);
        LibEntitlement.layout().activationDelay = delay;
        emit EntitlementActivationDelaySet(delay);
    }

    // ── Claims ───────────────────────────────────────────────────────────────
    //
    // Anyone may submit a claim; the USDC always goes to the account the
    // leaf names (for a miner, its registered payout address), so there is
    // nothing to gain by claiming for someone else.

    function claimMinerEntitlement(uint256 registrationId, uint256 lifetime, bytes32[] calldata proof)
        external
        returns (uint256 paid)
    {
        LibEntitlement.Layout storage e = _live();
        require(
            MerkleProof.verify(proof, e.current.minerRoot, LibEntitlement.minerLeaf(registrationId, lifetime)),
            "invalid miner proof"
        );
        paid = _advance(e.minerWithdrawn, registrationId, lifetime);
        require(e.minerClaimed + paid <= e.current.minerTotal, "exceeds committed miner total");
        e.minerClaimed += paid;

        address payout = LibMinerPayout.payoutOf(DiamondStorage.getStorage(), registrationId);
        require(payout != address(0), "miner has no payout address");
        _pay(payout, paid);
        emit MinerEntitlementClaimed(registrationId, payout, paid, lifetime);
    }

    function claimEvaluatorEntitlement(address recipient, uint256 lifetime, bytes32[] calldata proof)
        external
        returns (uint256 paid)
    {
        LibEntitlement.Layout storage e = _live();
        require(
            MerkleProof.verify(proof, e.current.evaluatorRoot, LibEntitlement.accountLeaf(recipient, lifetime)),
            "invalid evaluator proof"
        );
        paid = _advance(e.evaluatorWithdrawn, recipient, lifetime);
        require(e.evaluatorClaimed + paid <= e.current.evaluatorTotal, "exceeds committed evaluator total");
        e.evaluatorClaimed += paid;
        _pay(recipient, paid);
        emit EvaluatorEntitlementClaimed(recipient, paid, lifetime);
    }

    function _live() internal view returns (LibEntitlement.Layout storage e) {
        e = LibEntitlement.layout();
        require(e.published, "no entitlement roots published");
    }

    function _advance(mapping(uint256 => uint256) storage withdrawn, uint256 key, uint256 lifetime)
        internal
        returns (uint256)
    {
        uint256 already = withdrawn[key];
        require(lifetime > already, "nothing to claim");
        withdrawn[key] = lifetime;
        return lifetime - already;
    }

    function _advance(mapping(address => uint256) storage withdrawn, address key, uint256 lifetime)
        internal
        returns (uint256)
    {
        uint256 already = withdrawn[key];
        require(lifetime > already, "nothing to claim");
        withdrawn[key] = lifetime;
        return lifetime - already;
    }

    function _pay(address to, uint256 amount) internal {
        LibRevenue.layout().unclaimed -= amount;
        IERC20(DiamondStorage.getStorage().usdcToken).safeTransfer(to, amount);
    }

    // ── Views ────────────────────────────────────────────────────────────────

    /// @notice The live roots, the epoch they were settled in, and whether any
    /// have been published yet.
    function entitlementRoots()
        external
        view
        returns (LibEntitlement.Roots memory roots, uint256 publishedEpoch, bool published)
    {
        LibEntitlement.Layout storage e = LibEntitlement.layout();
        return (e.current, e.publishedEpoch, e.published);
    }

    /// @notice When an epoch's roots were proposed, when they may activate,
    /// and whether an owner vetoed them.
    function entitlementProposal(uint256 epochId)
        external
        view
        returns (uint64 proposedAt, uint64 activatesAt, bool vetoed, uint64 delay)
    {
        LibEntitlement.Layout storage e = LibEntitlement.layout();
        proposedAt = e.proposedAt[epochId];
        delay = LibEntitlement.delay(e);
        activatesAt = proposedAt == 0 ? 0 : proposedAt + delay;
        vetoed = LibEntitlementPublishOps._isVetoed(e, epochId);
    }

    /// @notice The Protocol_State_Root a set of roots hashes to — the value the
    /// node must pass to submitEpoch as `merkleRoot`.
    function protocolStateRootOf(LibEntitlement.Roots calldata r) external pure returns (bytes32) {
        return LibEntitlement.protocolStateRoot(r);
    }

    /// @notice Lifetime USDC already paid to each participant.
    function entitlementWithdrawn(uint256 minerRegistrationId, address account)
        external
        view
        returns (uint256 miner, uint256 asEvaluator)
    {
        LibEntitlement.Layout storage e = LibEntitlement.layout();
        return (e.minerWithdrawn[minerRegistrationId], e.evaluatorWithdrawn[account]);
    }

    /// @notice Σ paid out per class.
    function entitlementClaimed() external view returns (uint256 miner, uint256 evaluator) {
        LibEntitlement.Layout storage e = LibEntitlement.layout();
        return (e.minerClaimed, e.evaluatorClaimed);
    }
}
