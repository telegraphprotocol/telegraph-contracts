// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/LibParams.sol";
import "../libraries/DiamondStorage.sol";
import "../libraries/LibValidatorSetOps.sol";
import "../libraries/LibValidatorHandoffOps.sol";
import "../libraries/LibValidatorSeat.sol";
import "../libraries/LibObligations.sol";
import "../libraries/LibQuorum.sol";
import "../libraries/LibDiamond.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title ValidatorRegistryFacet
/// @notice Merged validator registry for TEL-33 (real BLS signing) and
/// TEL-40 (on-chain validator registry & staking), one registry, not two.
/// See docs/superpowers/specs/2026-09-07-bls-aggregate-signing-design.md.
///
/// Registration is permissionless, gated by a real Machina stake transfer
/// (not owner-gated, an earlier draft of this design was owner-gated to
/// match this diamond's current single-admin operating model, but the
/// whitepaper's actual model is permissionless-by-stake, and that's what
/// this implements). Unbonding/withdraw (initiateUnbond/cancelUnbond/
/// withdraw below) is implemented; delegated staking (whitepaper §3.4,
/// third-party addresses staking behind a validator for a cut of
/// emissions) is a separate, still-unbuilt feature, not part of this file.
///
/// Registration and the active-set recompute run from a linked library
/// (LibValidatorSetOps) through delegatecall on this diamond's storage, so the
/// facet deploys in one transaction under EIP-7825. The cap, list limit and
/// minimum stake live there. Functions, events and storage are unchanged.
contract ValidatorRegistryFacet {
    event ValidatorRegistered(address indexed managerKey, address indexed operatorKey, uint256 stakedMachina);
    event ValidatorEvicted(address indexed managerKey, uint256 refundedStake);
    event OperatorKeyRotated(
        address indexed managerKey, address indexed oldOperatorKey, address indexed newOperatorKey
    );
    event OperatorManagerApproved(address indexed operatorKey, address indexed managerKey);
    event BLSBypassSet(bool epochEnabled, bool jobEnabled);
    event ValidatorRegistrationOpenSet(bool open);
    event UnbondInitiated(address indexed managerKey, uint256 amount, uint256 unlockTime);
    event UnbondCancelled(address indexed managerKey, uint256 amount);
    event ValidatorWithdrawn(address indexed managerKey, uint256 amount);
    event ManagerHandoffProposed(address indexed managerKey, address indexed newManagerKey);
    event ManagerHandedOff(address indexed oldManagerKey, address indexed newManagerKey);
    event ValidatorDescriptionSet(
        address indexed managerKey, address indexed operatorKey, LibValidatorHandoffOps.Description description
    );

    /// Explicit, owner-gated test-only escape hatch, satisfies the
    /// ticket's acceptance criterion ("dev-mode placeholder path removed or
    /// explicitly gated behind a test-only flag"). Defaults to false
    /// (verification mandatory); replaces the old implicit
    /// `blsPublicKey[0] == 0` convention entirely, not just patches it.
    /// Epoch and job bypass are set independently so a caller can disable
    /// verification on one surface without silently disabling the other.
    /// WARNING: turning the bypass off makes every settlement depend on the
    /// hand-written, unaudited BLS library (BLS.sol). Audit or replace it first.
    function setBLSBypass(bool epochEnabled, bool jobEnabled) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();
        ds.blsBypassEpochEnabled = epochEnabled;
        ds.blsBypassJobEnabled = jobEnabled;
        emit BLSBypassSet(epochEnabled, jobEnabled);
    }

    function blsBypass() external view returns (bool epochEnabled, bool jobEnabled) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        return (ds.blsBypassEpochEnabled, ds.blsBypassJobEnabled);
    }

    /// Opens validator registration to anyone, or closes it to everyone.
    /// Closed by default: until multi-validator consensus exists, the network
    /// runs one validator, and anyone else joining the active set would raise
    /// tau() past what that validator signs alone, halting settlement.
    function setValidatorRegistrationOpen(bool open) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();
        ds.validatorRegistrationOpen = open;
        emit ValidatorRegistrationOpenSet(open);
    }

    event ValidatorSeatApproved(address indexed managerKey, bool approved);

    /// Lets one named manager register (its own stake and proof of possession)
    /// while registration stays closed, so seating a validator never opens it to
    /// anyone. Used up by that registration.
    function approveValidatorSeat(address managerKey, bool approved) external {
        LibDiamond.enforceIsContractOwner();
        LibValidatorSeat.layout().approved[managerKey] = approved;
        emit ValidatorSeatApproved(managerKey, approved);
    }

    function validatorSeatApproved(address managerKey) external view returns (bool) {
        return LibValidatorSeat.layout().approved[managerKey];
    }

    /// @notice The stake a new validator must post now: one whole stake token.
    function validatorMinStake() external view returns (uint256) {
        return LibValidatorSetOps.minStake();
    }

    function validatorRegistrationOpen() external view returns (bool) {
        return DiamondStorage.getStorage().validatorRegistrationOpen;
    }

    function registerValidatorProfile(
        address operatorKey,
        bytes calldata blsPubkey,
        bytes calldata popSig,
        uint256 stakeAmount
    ) external {
        LibValidatorSetOps.register(operatorKey, blsPubkey, popSig, stakeAmount);
    }

    /// @notice Offer this validator's manager role to `newManagerKey` (zero
    /// withdraws the offer); it moves when that key calls acceptManager. The
    /// way to retire a manager key (AUD-19).
    function proposeManager(address newManagerKey) external {
        LibValidatorHandoffOps.proposeManager(newManagerKey);
    }

    /// @notice Take the manager role `oldManagerKey` offered the caller.
    function acceptManager(address oldManagerKey) external {
        LibValidatorHandoffOps.acceptManager(oldManagerKey);
    }

    function proposedManager(address managerKey) external view returns (address) {
        return LibValidatorHandoffOps.proposedManager(managerKey);
    }

    /// @notice The validator's public description, set by its manager key and
    /// changeable any time: moniker (display name), domain (its node's public
    /// API, host:port), p2p address, website, security contact, details. At
    /// most 70, 255, 255, 140, 140 and 280 bytes; each call replaces them all.
    function setValidatorDescription(LibValidatorHandoffOps.Description calldata d) external {
        LibValidatorHandoffOps.setDescription(d);
    }

    /// @notice A validator's description, by its manager or operator key.
    function validatorDescription(address operatorOrManager)
        external
        view
        returns (LibValidatorHandoffOps.Description memory)
    {
        return LibValidatorHandoffOps.description(_resolveManager(DiamondStorage.getStorage(), operatorOrManager));
    }

    /// @notice An operator key lets `managerKey` bind it, once (zero withdraws).
    /// Needed before registering or rotating to a key other than the manager's own.
    function approveOperatorManager(address managerKey) external {
        LibValidatorHandoffOps.approveOperatorManager(managerKey);
    }

    function rotateOperatorKey(address newOperatorKey) external {
        LibValidatorHandoffOps.rotateOperatorKey(newOperatorKey);
    }

    /// Starts the 21-day unbonding window for the caller's own stake.
    /// Zeroing stakedMachina immediately is the only state change needed to
    /// drop this validator out of the NEXT recompute (LibValidatorSetOps): the
    /// selection loop's `stake > bestStake` comparison starts at 0, so a
    /// stake of exactly 0 is never selected. This is the same mechanism a
    /// stake INCREASE already relies on to take effect only at the next
    /// epoch boundary, not immediately, and no active-flag special case here
    /// either. Reverts if this is the sole active validator, mirroring why
    /// the bootstrap exception exists: the network must never reach zero
    /// active validators.
    function initiateUnbond() external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        DiamondStorage.ValidatorProfile storage p = ds.validatorsByManager[msg.sender];
        require(p.managerKey == msg.sender, "not a registered manager");
        DiamondStorage.UnbondRequest storage w = ds.pendingUnbonds[msg.sender];
        require(w.amount == 0, "unbond already pending");
        // _activeStakedCount, not _activeCount: initiateUnbond never flips
        // `active` (only the next recompute does), so a raw active-flag
        // count would let two validators each independently pass "not the
        // last one" by checking a flag neither of their own calls updates,
        // race-emptying the active set (audit 2026-09-15).
        require(!(p.active && _activeStakedCount(ds) == 1), "cannot unbond the last active validator");

        uint256 amount = p.stakedMachina;
        // whitepaper §3.2: 21 days at genesis; the admin may set 7-60 (LibParams).
        uint256 unlockTime = block.timestamp + LibParams.unbondPeriod();
        w.amount = amount;
        w.unlockTime = unlockTime;

        p.stakedMachina = 0;

        emit UnbondInitiated(msg.sender, amount, unlockTime);
    }

    /// Aborts a pending unbond and restores the caller's stake. Restored
    /// stake only re-activates them (if competitive again) at the next
    /// epoch boundary through the normal recomputeActiveSet() path, same
    /// symmetry as initiateUnbond, no forced immediate reactivation.
    function cancelUnbond() external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        DiamondStorage.ValidatorProfile storage p = ds.validatorsByManager[msg.sender];
        require(p.managerKey == msg.sender, "not a registered manager");
        DiamondStorage.UnbondRequest storage w = ds.pendingUnbonds[msg.sender];
        require(w.amount > 0, "no pending unbond");

        uint256 amount = w.amount;
        p.stakedMachina = amount;
        w.amount = 0;
        w.unlockTime = 0;

        emit UnbondCancelled(msg.sender, amount);
    }

    /// Pays out a fully-elapsed unbond. Does NOT require a live profile:
    /// eviction (LibValidatorSetOps) can delete validatorsByManager while a
    /// pending unbond is still ticking, and that claim must still be
    /// payable here once its original 21-day timer elapses, not force-paid
    /// early just because the profile is gone. Only cleans up
    /// validatorsByManager/operatorToManager/validatorList if a profile
    /// still exists (the normal, non-evicted path).
    function withdraw() external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        DiamondStorage.UnbondRequest storage w = ds.pendingUnbonds[msg.sender];
        require(w.amount > 0, "no pending unbond");
        require(block.timestamp >= w.unlockTime, "timelock active");
        // Its seat still counts in tau until the set is recomputed: leaving
        // with the stake first could stall a small set for good (audit D-R04).
        require(!_seated(ds, msg.sender), "still in the active set until the next recompute");

        uint256 amount = w.amount;
        w.amount = 0;
        w.unlockTime = 0;

        DiamondStorage.ValidatorProfile storage p = ds.validatorsByManager[msg.sender];
        if (p.managerKey == msg.sender) {
            LibValidatorHandoffOps.clear(msg.sender);
            address operatorKey = p.operatorKey;
            delete ds.operatorToManager[operatorKey];
            delete ds.validatorsByManager[msg.sender];

            uint256 len = ds.validatorList.length;
            for (uint256 i = 0; i < len; i++) {
                if (ds.validatorList[i] == msg.sender) {
                    ds.validatorList[i] = ds.validatorList[len - 1];
                    ds.validatorList.pop();
                    break;
                }
            }
        } else {
            LibObligations.subEvictedUnbond(amount); // no profile: the claim an eviction left
        }

        require(IERC20(ds.machinaToken).transfer(msg.sender, amount), "withdraw transfer failed");
        emit ValidatorWithdrawn(msg.sender, amount);
    }

    /// @notice Amount and unlock time of a pending unbond, if any.
    function pendingUnbond(address manager) external view returns (uint256 amount, uint256 unlockTime) {
        DiamondStorage.UnbondRequest storage w = DiamondStorage.getStorage().pendingUnbonds[manager];
        return (w.amount, w.unlockTime);
    }

    /// Operator keys of the frozen active set, in bit order: entry i is bit i
    /// of submitEpoch's signerBitmap. Fixed until the next accepted
    /// submission. A seat whose validator is no longer active (withdrew
    /// during the period, perhaps re-registered) reads address(0): it cannot
    /// sign, and keeping the seat means no other bit moves.
    function getActiveValidators() external view returns (address[] memory active) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        uint256 n = ds.activeSet.length;
        active = new address[](n);
        for (uint256 i = 0; i < n; i++) {
            DiamondStorage.ValidatorProfile storage p = ds.validatorsByManager[ds.activeSet[i]];
            if (p.active) active[i] = p.operatorKey;
        }
    }

    /// Validator_Set_ID in the Consensus_Message validators sign (whitepaper
    /// v2 E.4). Changes only when the frozen active set does.
    function validatorSetId() external view returns (bytes32) {
        return DiamondStorage.getStorage().validatorSetId;
    }

    function isActiveValidator(address operatorOrManager) external view returns (bool) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        address manager = _resolveManager(ds, operatorOrManager);
        return manager != address(0) && ds.validatorsByManager[manager].active;
    }

    function pubkeyOf(address operatorOrManager) external view returns (bytes memory) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        address manager = _resolveManager(ds, operatorOrManager);
        return ds.validatorsByManager[manager].blsPubkey;
    }

    /// This validator's bit in submitEpoch's signerBitmap: its position in the
    /// frozen active set. Stable for the whole period, since the set only
    /// changes at an accepted submission. Not found unless the validator can
    /// actually sign this period: a member that withdrew keeps its seat, but
    /// submitEpoch rejects its bit, so reporting it would only waste a
    /// submission's gas.
    function indexOf(address operatorOrManager) external view returns (uint256 idx, bool found) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        address manager = _resolveManager(ds, operatorOrManager);
        if (manager == address(0) || !ds.validatorsByManager[manager].active) return (0, false);
        uint256 n = ds.activeSet.length;
        for (uint256 i = 0; i < n; i++) {
            if (ds.activeSet[i] == manager) return (i, true);
        }
        return (0, false);
    }

    /// Whitepaper v2 E.4: the signers submitEpoch and transitionToTerminal
    /// need (LibQuorum.tau).
    function tau() public view returns (uint256) {
        return LibQuorum.tau(DiamondStorage.getStorage());
    }

    function _resolveManager(DiamondStorage.AppStorage storage ds, address operatorOrManager)
        private
        view
        returns (address)
    {
        if (ds.validatorsByManager[operatorOrManager].managerKey == operatorOrManager) return operatorOrManager;
        return ds.operatorToManager[operatorOrManager];
    }

    function _activeCount(DiamondStorage.AppStorage storage ds) private view returns (uint256 n) {
        for (uint256 i = 0; i < ds.validatorList.length; i++) {
            if (ds.validatorsByManager[ds.validatorList[i]].active) n++;
        }
    }

    /// Like _activeCount, but excludes an active validator who has already
    /// zeroed their own stake via a pending unbond (initiateUnbond never
    /// flips `active`, only the next recompute does). Used specifically by
    /// initiateUnbond's "not the last active validator" guard, which must
    /// know how many validators would still legitimately be active if a
    /// recompute ran right now, not how many still carry a stale flag
    /// (audit 2026-09-15).
    function _activeStakedCount(DiamondStorage.AppStorage storage ds) private view returns (uint256 n) {
        for (uint256 i = 0; i < ds.validatorList.length; i++) {
            DiamondStorage.ValidatorProfile storage p = ds.validatorsByManager[ds.validatorList[i]];
            if (p.active && p.stakedMachina > 0) n++;
        }
    }

    /// Called once per epoch by SettlementFacet.submitEpoch, right after
    /// the epoch is marked settled -- reuses that transaction's existing
    /// authority and once-per-epoch timing (whitepaper §5.2: the active
    /// set is recomputed "at each epoch boundary", not on every write).
    ///
    /// The owner may run it too. A seat whose validator has
    /// unbonded still counts in tau until the set is recomputed, and with two
    /// or three validators the rest can never sign enough for a submission to
    /// do it (audit D-R04). The members follow stake either way: the owner
    /// picks none of them.
    function recomputeActiveSet() external {
        if (msg.sender != address(this)) {
            LibDiamond.enforceIsContractOwner();
        }
        LibValidatorSetOps.recompute();
    }

    function _seated(DiamondStorage.AppStorage storage ds, address manager) private view returns (bool) {
        for (uint256 i = 0; i < ds.activeSet.length; i++) {
            if (ds.activeSet[i] == manager) return true;
        }
        return false;
    }
}
