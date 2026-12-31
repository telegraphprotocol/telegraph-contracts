// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/DiamondStorage.sol";
import "../libraries/LibLedger.sol";
import "../libraries/LibLedgerUserOps.sol";
import "../libraries/LibLedgerActivationOps.sol";
import "../libraries/LibRootAttest.sol";
import "../libraries/LibPause.sol";
import "../libraries/LibGasRefundOps.sol";
import "../libraries/LibDiamond.sol";

/// @title LedgerFacet
/// @notice Agent escrow as a ledger root (LibLedger, docs/design/ledger-root.md):
/// deposits, the withdraw flow, charge limits, and the views. Balance =
/// deposited + credited − charged − withdrawn, with charged and credited from
/// the active root's leaf.
///
/// Withdraw: request on chain; the next root whose cutoff is REQUEST_LAG past
/// the request covers every earlier charge; once it is active, claim with a
/// proof of your leaf. A request also opens after fallbackDelay() against the
/// last active root (executeWithdrawFallback), so a dead node never traps
/// money. Nothing here is paused: deposits and withdrawals keep working while
/// the diamond is.
contract LedgerFacet {
    event Deposited(address indexed user, uint256 amount);
    event WithdrawRequested(address indexed user, uint256 amount, uint256 unlockTime);
    event WithdrawCancelled(address indexed user, uint256 amount);
    event WithdrawExecuted(address indexed user, uint256 amount);
    /// executeWithdraw paid less than the account's balance: escrow as a whole ran short (a bad root activated).
    event WithdrawShortPaid(address indexed user, uint256 owed, uint256 paid);
    event USDCTokenSet(address indexed oldToken, address indexed newToken);
    event DefaultChargeLimitSet(uint256 limit);
    event AgentChargeLimitSet(address indexed agent, uint256 limit);
    event LedgerChargeCapSet(uint256 cap);
    event LedgerGuardianSet(address guardian);
    // Emitted by LibLedgerOps (submitEpoch) and LibLedgerActivationOps (activateLedger, activateEntitlementRoots).
    event LedgerRootAccepted(
        uint256 indexed epochId,
        uint256 indexed seq,
        bytes32 tree,
        uint256 charged,
        uint256 credited,
        uint256 x402Booked,
        uint256 count,
        uint256 cutoff,
        uint256 activatesAt
    );
    event LedgerRootActivated(
        uint256 indexed epochId, uint256 indexed seq, uint256 chargedDelta, uint256 creditedDelta, uint256 x402Booked
    );
    /// reason: 1 vetoed, 2 totals decreased, 3 credits exceed free USDC, 4 overdrawn in aggregate.
    event LedgerRootActivationFailed(uint256 indexed epochId, uint256 indexed seq, uint8 reason);

    // ── Users ────────────────────────────────────────────────────────────────

    function depositUSDC(uint256 amount) external {
        _deposit(msg.sender, amount);
    }

    /// @notice Deposit into `beneficiary`'s escrow from your wallet. No
    /// signature: it only gives the beneficiary money (a sponsor, a treasury
    /// topping up agents, a cold wallet funding a hot key).
    function depositUSDCFor(address beneficiary, uint256 amount) external {
        require(beneficiary != address(0), "zero beneficiary");
        _deposit(beneficiary, amount);
    }

    function _deposit(address beneficiary, uint256 amount) internal {
        LibLedgerUserOps.deposit(beneficiary, amount);
    }

    /// @notice Ask to withdraw `amount`, replacing any earlier request (and its
    /// clock). The chain cannot see unrooted charges, so it does not check the
    /// balance: the payout clamps to it.
    function requestWithdraw(uint256 amount) external {
        require(amount > 0, "Invalid amount");
        require(amount <= type(uint64).max, "ledger: amount too large");
        LibLedger.Account storage a = LibLedger.layout().accounts[msg.sender];
        a.requested = uint64(amount);
        a.requestedAt = uint32(block.timestamp);
        emit WithdrawRequested(msg.sender, amount, block.timestamp + LibLedger.fallbackDelay());
    }

    function cancelWithdraw() external {
        LibLedger.Account storage a = LibLedger.layout().accounts[msg.sender];
        uint256 q = a.requested;
        require(q > 0, "No pending withdrawal");
        a.requested = 0;
        a.requestedAt = 0;
        emit WithdrawCancelled(msg.sender, q);
    }

    /// @notice Pays min(request, balance) against the active root `seq` (0
    /// only while no root ever activated), with a proof of the caller's leaf
    /// or of its absence (GET /v1/ledger/proof/:address gives the calldata).
    /// Opens once the active root's cutoff is REQUEST_LAG past the request.
    function executeWithdraw(uint64 seq, LibLedger.LeafProof[] calldata proofs) external returns (uint256) {
        return LibLedgerUserOps.executeWithdraw(seq, proofs);
    }

    /// @notice The dead-node path: fallbackDelay() after the request, pays
    /// against the active root whatever its cutoff, less the charges of every
    /// root still pending (they may activate later). proofs[0] proves the
    /// caller in the active root (empty if none); proofs[k] in the k-th
    /// non-vetoed root above it, in sequence order. Credits count only from
    /// the active root.
    function executeWithdrawFallback(uint64 activeSeq, LibLedger.LeafProof[][] calldata proofs)
        external
        returns (uint256)
    {
        return LibLedgerUserOps.executeWithdrawFallback(activeSeq, proofs);
    }

    /// @notice The caller's own charge limit per root, in USDC base units (0 = the default).
    /// It may only be lowered below the default (GHSA-g3wf part 2).
    function setMyChargeLimit(uint256 limit) external {
        uint256 d = LibLedger.layout().limits[address(0)].current;
        require(limit == 0 || d == 0 || limit <= d, "ledger: limit above default");
        LibLedgerUserOps.setLimit(msg.sender, limit);
        emit AgentChargeLimitSet(msg.sender, limit);
    }

    /// @notice Permissionless; refunds the settlement key's gas.
    function activateLedger(uint64 seq) external {
        uint256 startGas = gasleft();
        LibLedgerActivationOps.activate(seq, true);
        LibGasRefundOps.refund(startGas - gasleft()); // the node key's gas, from the Gas Subsidy Pool
    }

    /// @notice The guardian (the watcher's key) vetoes every pending root and
    /// pauses, e.g. when a root's leaf file is missing. It cannot unpause, spend
    /// or change anything else; the owner unpauses. The owner itself pauses and
    /// vetoes through its own functions, never as the watcher.
    function guardianHalt() external {
        require(msg.sender == LibLedger.layout().guardian, "ledger: not the guardian");
        LibLedger.halt();
    }

    // ── Owner ────────────────────────────────────────────────────────────────

    /// @notice Who may guardianHalt besides the owner (0 = nobody).
    function setLedgerGuardian(address g) external {
        LibDiamond.enforceIsContractOwner();
        LibLedger.layout().guardian = g;
        emit LedgerGuardianSet(g);
    }

    /// @notice The limit per root for agents with none of their own (0 = none, test chains only).
    function setDefaultChargeLimit(uint256 limit) external {
        LibDiamond.enforceIsContractOwner();
        _notZeroLive(limit);
        LibLedgerUserOps.setLimit(address(0), limit);
        emit DefaultChargeLimitSet(limit);
    }

    /// @notice The most a root may charge, all accounts together, per root
    /// since the newest non-vetoed one (0 = none, test chains only). Bounds a
    /// leaf no proof can open.
    function setLedgerChargeCap(uint256 cap) external {
        LibDiamond.enforceIsContractOwner();
        _notZeroLive(cap);
        require(cap <= type(uint64).max, "ledger: amount too large");
        LibLedger.layout().chargeCap = uint64(cap);
        emit LedgerChargeCapSet(cap);
    }

    /// @notice Set once at deploy; it may not move while USDC is owed (AUD-18).
    function setUSDCToken(address token) external {
        LibDiamond.enforceIsContractOwner();
        emit USDCTokenSet(LibLedgerUserOps.setUSDCToken(token), token);
    }

    /// 0 lifts the bound, it does not stop charges (adversarial 2026-12-10 AE-2).
    function _notZeroLive(uint256 v) private view {
        require(
            v != 0 || block.chainid == 31337 || block.chainid == 11155111 || block.chainid == 84532,
            "ledger: 0 lifts the bound"
        );
    }

    // ── Views ────────────────────────────────────────────────────────────────

    function ledgerAccount(address user)
        external
        view
        returns (uint256 deposited, uint256 withdrawn, uint256 requested, uint256 requestedAt)
    {
        LibLedger.Account storage a = LibLedger.layout().accounts[user];
        return (a.deposited, a.withdrawn, a.requested, a.requestedAt);
    }

    /// @notice The open request and the latest it unlocks (the fallback).
    function pendingWithdrawal(address user) external view returns (uint256 amount, uint256 unlockTime) {
        LibLedger.Account storage a = LibLedger.layout().accounts[user];
        if (a.requested == 0) return (0, 0);
        return (a.requested, uint256(a.requestedAt) + LibLedger.fallbackDelay());
    }

    /// @notice The open request, the cutoff a root needs to cover it, the
    /// fallback time, and whether executeWithdraw (the cutoff path) would pass
    /// the lock now. From fallbackAt, executeWithdrawFallback opens.
    function withdrawalStatus(address user)
        external
        view
        returns (uint256 requested, uint256 requestedAt, uint256 needsCutoff, uint256 fallbackAt, bool unlocked)
    {
        LibLedger.Account storage a = LibLedger.layout().accounts[user];
        requested = a.requested;
        if (requested == 0) return (0, 0, 0, 0, false);
        requestedAt = a.requestedAt;
        needsCutoff = requestedAt + LibLedger.REQUEST_LAG;
        fallbackAt = requestedAt + LibLedger.fallbackDelay();
        (LibLedger.Root storage r,) = LibLedger.activeRoot();
        unlocked = r.cutoff >= needsCutoff;
    }

    /// @notice Root `seq`, or all zeros when it is not in the ring.
    function ledgerRoot(uint64 seq) external view returns (LibLedger.Root memory r) {
        r = LibLedger.root(seq);
        if (seq == 0 || r.seq != seq) delete r;
    }

    function activeLedgerRoot() external view returns (LibLedger.Root memory r) {
        (r,) = LibLedger.activeRoot();
    }

    function ledgerRootState(uint64 seq)
        external
        view
        returns (bool inRing, bool vetoed, bool challengeable, bool activatable, uint256 activatesAt)
    {
        LibLedger.Root storage r = LibLedger.root(seq);
        inRing = seq != 0 && r.seq == seq;
        if (!inRing) return (false, false, false, false, 0);
        vetoed = LibLedger.isVetoed(r);
        challengeable = LibLedger.challengeable(r, seq);
        uint256 d = LibLedger.delay();
        activatesAt = uint256(r.acceptedAt) + d;
        activatable = !vetoed && seq > LibLedger.layout().activeSeq && block.timestamp >= activatesAt
            && !LibPause.layout().paused && (d == 0 || seq <= LibRootAttest.layout().verifiedThrough);
    }

    /// @notice deposited and withdrawn are net of their common part (each
    /// deposit rebases them), not lifetime figures; only the difference is meaningful.
    function ledgerTotals()
        external
        view
        returns (uint256 deposited, uint256 withdrawn, uint256 x402Applied, uint256 escrowLiability, uint256 chargeCap)
    {
        LibLedger.Layout storage l = LibLedger.layout();
        return (l.totalDeposited, l.totalWithdrawn, l.x402Applied, LibLedger.escrowLiability(), l.chargeCap);
    }

    /// @notice `account`'s balance under root `seq` (0: no root), checked
    /// against its proof: lets an SDK verify the node's number. Saturates at 0.
    function ledgerBalance(address account, uint64 seq, LibLedger.LeafProof[] calldata proofs)
        external
        view
        returns (uint256)
    {
        return LibLedgerUserOps.balanceOf(account, seq, proofs);
    }

    /// @notice The limit per root the node applies to `agent` (0 = none).
    function chargeLimitOf(address agent) external view returns (uint256) {
        return LibLedger.strictLimit(agent);
    }

    /// @notice The limit challenges apply to `agent`: the highest in force in
    /// the last LENIENT_WINDOW (type(uint256).max = none).
    function challengeLimitOf(address agent) external view returns (uint256) {
        return LibLedgerUserOps.lenientLimit(agent);
    }

    function ledgerGuardian() external view returns (address) {
        return LibLedger.layout().guardian;
    }

    function ledgerHeaderHash(LibLedger.Header calldata h) external pure returns (bytes32) {
        return LibLedger.headerHash(h);
    }
}
