// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibLedger.sol";
import "./LibEscrow.sol";
import "./LibEpochMeta.sol";
import "./LibRevenue.sol";
import "./LibPause.sol";
import "./LibRootAttest.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title LibLedgerActivationOps
/// @notice Activating ledger roots (SPEC §3.2): the money checks and the move
/// to revenue. A linked library run through delegatecall on the diamond's
/// storage, called from LibLedgerOps (accept at delay 0), LibEntitlementPublishOps
/// (activateEpoch) and LedgerFacet (activate). Split from LibLedgerOps so each
/// deploys in one transaction with room for a fix (audit M3).
///
/// At activation the root's charges since the active root, and the x402 USDC
/// booked since the last activation, become one revenue period; its x402
/// credits become escrow. A vetoed root never moves anything.
library LibLedgerActivationOps {
    event LedgerRootActivated(
        uint256 indexed epochId, uint256 indexed seq, uint256 chargedDelta, uint256 creditedDelta, uint256 x402Booked
    );
    /// A soft activation left the root pending (audit M2): the watcher alerts on it.
    event LedgerRootActivationFailed(uint256 indexed epochId, uint256 indexed seq, uint8 reason);

    uint8 internal constant FAIL_VETOED = 1;
    uint8 internal constant FAIL_TOTALS_DECREASED = 2;
    uint8 internal constant FAIL_CREDITS_NOT_FREE = 3;
    uint8 internal constant FAIL_OVERDRAWN = 4;

    /// @notice Activates root `seq`. `strict`: revert on a failed check (LedgerFacet.activateLedger);
    /// else return without a change.
    function activate(uint64 seq, bool strict) external {
        _activate(seq, strict);
    }

    /// @notice Activates `epochId`'s root if it is due, newer than the active
    /// one, not vetoed and its money checks pass; otherwise does nothing.
    /// activateEntitlementRoots calls it, so a stuck ledger root never blocks
    /// the entitlement roots.
    function activateEpoch(uint256 epochId) external {
        uint256 seq = LibEpochMeta.stateSequence(epochId);
        LibLedger.Root storage r = LibLedger.root(seq);
        if (
            seq == 0 || r.seq != seq || seq <= LibLedger.layout().activeSeq
                || block.timestamp < uint256(r.acceptedAt) + LibLedger.delay() || LibLedger.isVetoed(r)
                || !LibRootAttest.verified(seq)
        ) return;
        _activate(uint64(seq), false);
    }

    function _activate(uint64 seq, bool strict) private {
        LibPause.whenNotPaused();
        LibLedger.Layout storage l = LibLedger.layout();
        LibLedger.Root storage r = LibLedger.root(seq);
        require(seq != 0 && r.seq == seq, "ledger: no such root");
        require(seq > l.activeSeq, "ledger: root not newer than the active one");
        require(block.timestamp >= uint256(r.acceptedAt) + LibLedger.delay(), "ledger: activation delay not over");
        require(LibRootAttest.verified(seq), "ledger: root not verified");
        // Soft too: at delay 0 an epoch vetoed before it settled must still be submittable.
        if (LibLedger.isVetoed(r)) {
            _fail(strict, r, FAIL_VETOED, "ledger: root vetoed");
            return;
        }

        (LibLedger.Root storage a,) = LibLedger.activeRoot();
        // The cutoff too: a root accepted against an older active root must not move it back.
        if (r.charged < a.charged || r.credited < a.credited || r.cutoff < a.cutoff) {
            _fail(strict, r, FAIL_TOTALS_DECREASED, "ledger: totals decreased");
            return;
        }
        uint256 dChg = r.charged - a.charged;
        uint256 dCred = r.credited - a.credited;
        uint256 dBook = r.x402Booked > l.x402Applied ? r.x402Booked - l.x402Applied : 0;
        uint256 booked;
        if (dCred != 0 || dBook != 0) {
            // USDC nobody is owed, before the switch: what x402 payers sent and
            // no root has credited or booked yet.
            DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
            uint256 held = IERC20(ds.usdcToken).balanceOf(address(this));
            uint256 owed = LibEscrow.usdcObligations(ds);
            uint256 free = held > owed ? held - owed : 0;
            if (dCred > free) {
                _fail(strict, r, FAIL_CREDITS_NOT_FREE, "ledger: credits exceed USDC nobody is owed");
                return;
            }
            // What does not fit waits for a later activation.
            booked = dBook < free - dCred ? dBook : free - dCred;
        }
        if (uint256(l.totalDeposited) + r.credited < uint256(l.totalWithdrawn) + r.charged) {
            _fail(strict, r, FAIL_OVERDRAWN, "ledger: overdrawn in aggregate");
            return;
        }

        l.activeSeq = seq;
        l.x402Applied += uint64(booked);
        uint256 epochId = r.epochId;
        uint256 usdc = dChg + booked;
        LibEpochMeta.setNet(epochId, usdc);
        LibRevenue.split(epochId, usdc + LibRevenue.foldJobs(epochId));
        emit LedgerRootActivated(epochId, seq, dChg, dCred, booked);
    }

    function _fail(bool strict, LibLedger.Root storage r, uint8 code, string memory reason) private {
        if (strict) revert(reason);
        emit LedgerRootActivationFailed(r.epochId, r.seq, code);
    }
}
