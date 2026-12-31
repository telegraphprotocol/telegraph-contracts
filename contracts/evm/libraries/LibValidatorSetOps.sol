// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./LibParams.sol";
import "./LibValidatorHandoffOps.sol";
import "./DiamondStorage.sol";
import "./LibBLSOps.sol";
import "./LibValidatorSeat.sol";
import "./LibObligations.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";

/// @title LibValidatorSetOps
/// @notice The bodies of ValidatorRegistryFacet's validator registration
/// (stake, proof of possession, eviction when the list is full) and of the
/// active-set recompute that submitEpoch triggers. A linked library run
/// through delegatecall on the diamond's storage with the caller's msg.sender
/// (the manager key), exactly as the facet's own code did; separate only so the
/// facet deploys in one transaction under EIP-7825. The facet's design notes
/// and audit history apply unchanged.
library LibValidatorSetOps {
    uint256 internal constant VALIDATOR_CAP = 64; // N_genesis, whitepaper §12
    // ponytail: hard cap on the registration list itself, well above
    // VALIDATOR_CAP, so a spam-registration flood can't grow the recompute's
    // O(n^2) scan into a gas-DoS for every future registration/stake change.
    uint256 internal constant MAX_VALIDATOR_LIST = 256;
    // ponytail: floor to make spam registration cost something real.
    uint256 internal constant MIN_STAKE_MACHINA = 1 ether;

    // Same signatures as ValidatorRegistryFacet's, so the logs are identical.
    event ValidatorRegistered(address indexed managerKey, address indexed operatorKey, uint256 stakedMachina);
    event ValidatorEvicted(address indexed managerKey, uint256 refundedStake);

    /// @notice The stake a new validator must post: one whole unit of the stake
    /// token (setMachina), whatever its decimals; 1e18 when it has none set.
    function minStake() public view returns (uint256) {
        address t = DiamondStorage.getStorage().machinaToken;
        if (t.code.length == 0) return MIN_STAKE_MACHINA;
        try IERC20Metadata(t).decimals() returns (uint8 d) {
            return 10 ** uint256(d);
        } catch {
            return MIN_STAKE_MACHINA;
        }
    }

    /// @notice registerValidatorProfile for msg.sender (the manager key).
    function register(address operatorKey, bytes calldata blsPubkey, bytes calldata popSig, uint256 stakeAmount)
        external
    {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibValidatorHandoffOps.clear(msg.sender); // a stale offer never survives a re-registration
        // Closed: only a manager the owner approved by name (approveValidatorSeat), once.
        LibValidatorSeat.Layout storage seat = LibValidatorSeat.layout();
        require(ds.validatorRegistrationOpen || seat.approved[msg.sender], "validator registration is closed");
        delete seat.approved[msg.sender];
        require(stakeAmount >= minStake(), "stake below minimum");
        require(ds.validatorsByManager[msg.sender].managerKey == address(0), "already registered");
        // Blocks re-registration while an old unbond claim (e.g. from an
        // eviction that force-exited this manager key mid-unbond) is still
        // outstanding. Without this, cancelUnbond() below would apply that
        // stale claim to the freshly-registered profile: `p.stakedMachina =
        // amount` overwrites the real stake just paid via transferFrom
        // with the old pending amount, corrupting the accounting (audit
        // 2026-09-15's original concern, now closed here instead of by
        // paying the claim out early at eviction time -- see
        // _evictLowestStaked).
        require(ds.pendingUnbonds[msg.sender].amount == 0, "settle pending unbond before re-registering");
        require(operatorKey != address(0), "zero operator");
        require(ds.operatorToManager[operatorKey] == address(0), "operator key already bound");
        // Keys are one role each across validators, or _resolveManager is ambiguous (GHSA-m7x2).
        require(ds.validatorsByManager[operatorKey].managerKey == address(0), "operator key is a manager");
        require(ds.operatorToManager[msg.sender] == address(0), "manager key is an operator");
        require(blsPubkey.length == BLS.G2_BYTES, "bad pubkey length");
        LibValidatorHandoffOps.useOperatorConsent(operatorKey);

        // Full list: evict the lowest-staked profile (refunding its stake)
        // if this registration outbids it, rather than locking out every
        // future validator permanently once 256 spam registrations land.
        // A caller whose stake doesn't beat the current floor just reverts,
        // same as before — this only changes behavior when the newcomer
        // actually deserves a spot.
        if (ds.validatorList.length >= MAX_VALIDATOR_LIST) {
            _evictLowestStaked(ds, stakeAmount);
        }

        // Proof of possession: msg.sender (the manager key) must actually
        // hold the private key matching blsPubkey, proven by signing their
        // own address. Registration is closed by default, but the owner
        // can open it to anyone (validatorRegistrationOpen), and then any
        // caller can attempt it, not just a trusted admin.
        //
        // Uses BLS.verifyPoP (a dedicated domain, not BLS.verify's
        // epoch/job domain) so a PoP signature can never double as a valid
        // signature over an epoch or job message, or vice versa. Also
        // rejects the identity element on both signature and pubkey —
        // e(0, -G2) * e(H(m), 0) = 1 for ANY message with neither a real
        // key nor a real signature, so without this an all-zero pubkey +
        // all-zero signature "proves possession" of nothing.
        bytes32 popMessage = keccak256(abi.encodePacked(msg.sender));
        require(LibBLSOps.verifyPoP(popSig, popMessage, blsPubkey), "invalid proof of possession");
        LibValidatorHandoffOps.claimKey(blsPubkey);

        // Real stake, pulled from the external MachinaToken contract
        // (ds.machinaToken, set via AdminFacet.setMachina), not the
        // parallel ERC20Facet implementation also cut into this diamond.
        require(IERC20(ds.machinaToken).transferFrom(msg.sender, address(this), stakeAmount), "stake transfer failed");

        ds.validatorsByManager[msg.sender] = DiamondStorage.ValidatorProfile({
            managerKey: msg.sender,
            operatorKey: operatorKey,
            blsPubkey: blsPubkey,
            stakedMachina: stakeAmount,
            active: false // set by _recomputeActiveSet below
        });
        ds.operatorToManager[operatorKey] = msg.sender;
        ds.validatorList.push(msg.sender);
        emit ValidatorRegistered(msg.sender, operatorKey, stakeAmount);

        // Bootstrap exception: the very first validator ever has no prior
        // submitEpoch to wait for, so activate immediately instead of
        // leaving the network with zero active validators until one
        // happens. Without this, submitEpoch's own active-only bitmap
        // check (SettlementFacet.sol) could never be satisfied by anyone,
        // ever, on a fresh network with BLS bypass off -- a genuine
        // deadlock, not just a slower bootstrap. A full recompute rather
        // than a bare `active = true`, so the frozen set and its
        // Validator_Set_ID exist before the first submission needs them.
        if (ds.validatorList.length == 1) {
            _recomputeActiveSet(ds);
        }
    }

    /// @notice The active-set recompute (ValidatorRegistryFacet.recomputeActiveSet,
    /// after its only-the-diamond check).
    function recompute() external {
        _recomputeActiveSet(DiamondStorage.getStorage());
    }

    /// Finds the lowest-staked currently-INACTIVE registered validator and,
    /// only if `newStake` actually beats it, evicts them: refunds their
    /// stake, clears their profile, and swap-removes them from
    /// validatorList. The swap-remove moves no signerBitmap bit: bits index
    /// the frozen activeSet, not validatorList.
    ///
    /// Never considers an active validator an eviction candidate — the old
    /// "list full -> revert" behavior could never remove any validator,
    /// active or not; eviction now can remove someone, so it must not be
    /// able to bump a validator that's actually part of the current
    /// signing/quorum set out from under it. If literally every registrant
    /// is active (impossible today: VALIDATOR_CAP=64 active slots < the
    /// MAX_VALIDATOR_LIST=256 this function only runs at), lowestStake
    /// stays at its max sentinel and the require below reverts, same as a
    /// genuinely-too-low newStake would (audit 2026-09-11).
    function _evictLowestStaked(DiamondStorage.AppStorage storage ds, uint256 newStake) internal {
        uint256 len = ds.validatorList.length;
        uint256 lowestIdx = 0;
        uint256 lowestStake = type(uint256).max;
        for (uint256 i = 0; i < len; i++) {
            DiamondStorage.ValidatorProfile storage p = ds.validatorsByManager[ds.validatorList[i]];
            if (p.active) continue;
            if (p.stakedMachina < lowestStake) {
                lowestStake = p.stakedMachina;
                lowestIdx = i;
            }
        }
        require(newStake > lowestStake, "validator list full, stake too low to evict");

        address evicted = ds.validatorList[lowestIdx];
        uint256 refund = ds.validatorsByManager[evicted].stakedMachina;

        // A mid-unbond validator's stakedMachina is already zeroed by
        // initiateUnbond, and their real claim sits in pendingUnbonds
        // instead -- deliberately left untouched here rather than paid out
        // early: UNBOND_PERIOD is a security window, and forced eviction
        // must not be a way to shortcut it (a manager could otherwise
        // self-evict via initiateUnbond, which drives their stake to 0,
        // the global minimum, guaranteeing they're picked here the next
        // time anyone registers into a full list). The claim stays
        // withdrawable later, once its original unlockTime elapses, via
        // withdraw() -- which no longer requires a live profile. The
        // registerValidatorProfile re-registration guard (see there)
        // prevents this dangling claim from corrupting a fresh profile via
        // cancelUnbond in the meantime (audit 2026-09-15's original
        // concern, closed there instead of here).

        LibValidatorHandoffOps.clear(evicted);
        LibObligations.addEvictedUnbond(ds.pendingUnbonds[evicted].amount);
        delete ds.operatorToManager[ds.validatorsByManager[evicted].operatorKey];
        delete ds.validatorsByManager[evicted];

        ds.validatorList[lowestIdx] = ds.validatorList[len - 1];
        ds.validatorList.pop();

        require(IERC20(ds.machinaToken).transfer(evicted, refund), "eviction refund failed");
        emit ValidatorEvicted(evicted, refund);
    }

    /// ponytail: O(cap * len) full rescan-and-reselect on every call, where
    /// cap is VALIDATOR_CAP (64, the outer selection loop) but len is
    /// bounded by MAX_VALIDATOR_LIST (256, the inner scan over every
    /// registrant, not just active ones) -- worst case ~16k iterations,
    /// not 64^2. Revisit with a sorted structure if this ever needs to run
    /// more than once per epoch.
    function _recomputeActiveSet(DiamondStorage.AppStorage storage ds) private {
        uint256 len = ds.validatorList.length;
        uint256 cap = len < VALIDATOR_CAP ? len : VALIDATOR_CAP;
        bool[] memory selected = new bool[](len);
        uint256 n = 0;
        for (uint256 k = 0; k < cap; k++) {
            uint256 bestIdx = type(uint256).max;
            uint256 bestStake = 0;
            for (uint256 i = 0; i < len; i++) {
                if (selected[i]) continue;
                uint256 stake = ds.validatorsByManager[ds.validatorList[i]].stakedMachina;
                if (stake > bestStake) {
                    bestStake = stake;
                    bestIdx = i;
                }
            }
            if (bestIdx == type(uint256).max) break;
            selected[bestIdx] = true;
            n++;
        }

        // Freeze the set for the next period, in validatorList order (the
        // order getActiveValidators always used). Overwritten in place, then
        // trimmed: most entries equal last period's, and a same-value write is
        // far cheaper than the fresh writes a delete-and-push would cost.
        address[] memory managers = new address[](n);
        uint256 prevLen = ds.activeSet.length;
        uint256 j = 0;
        for (uint256 i = 0; i < len; i++) {
            address m = ds.validatorList[i];
            ds.validatorsByManager[m].active = selected[i];
            if (!selected[i]) continue;
            managers[j] = m;
            if (j < prevLen) ds.activeSet[j] = m;
            else ds.activeSet.push(m);
            j++;
        }
        for (uint256 k = prevLen; k > n; k--) {
            ds.activeSet.pop();
        }
        ds.validatorSetId = keccak256(abi.encode(block.chainid, address(this), managers));
    }
}
