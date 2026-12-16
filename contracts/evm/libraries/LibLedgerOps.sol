// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./LibLedger.sol";
import "./LibLedgerActivationOps.sol";

/// @title LibLedgerOps
/// @notice Accepting ledger roots (SPEC §2.3). A linked library run through
/// delegatecall on the diamond's storage, called from LibSettlementOps (accept).
/// No money moves at accept; activation is LibLedgerActivationOps.
library LibLedgerOps {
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

    /// @notice Stores the root submitEpoch carried as sequence `seq`.
    function accept(uint256 epochId, uint256 seq, LibLedger.Header calldata h) external {
        LibLedger.Layout storage l = LibLedger.layout();
        (LibLedger.Root storage a,) = LibLedger.activeRoot();
        require(h.cutoff <= block.timestamp, "ledger: cutoff in the future");
        require(uint256(h.cutoff) + LibLedger.MAX_STALE >= block.timestamp, "ledger: root too stale");
        // Against the active root, not the last one: an honest root may undercut a vetoed one.
        require(h.cutoff >= a.cutoff, "ledger: cutoff before the active root's");
        require(
            h.charged >= a.charged && h.credited >= a.credited && h.x402Booked >= a.x402Booked,
            "ledger: totals decreased"
        );
        // Booking counts too: it also moves money to revenue. Booking an
        // activation left for later was counted when the base root was accepted.
        // Credits too: a credit is withdrawable money (security scan 2026-11-23 #45).
        uint256 cap = l.chargeCap;
        if (cap != 0) {
            LibLedger.Root storage b = _capBase(l, a, seq);
            require(
                _up(h.charged, b.charged) + _up(h.x402Booked, b.x402Booked) + _up(h.credited, b.credited)
                    <= cap * (seq - b.seq),
                "ledger: charge cap exceeded"
            );
        }
        require(h.count != 0 || (h.tree == 0 && h.charged == 0 && h.credited == 0), "ledger: empty tree with totals");
        // A zero tree with leaves proves nothing and would lock every withdrawal.
        require(h.count == 0 || h.tree != 0, "ledger: bad header");
        require(epochId <= type(uint40).max, "ledger: epoch id too large");

        // Free: never used, the active root or older, or vetoed. The active
        // root moves to ring[ACTIVE] first, so a full ring of vetoed roots
        // never blocks the next one.
        LibLedger.Root storage slot = l.ring[seq % LibLedger.RING];
        uint64 old = slot.seq;
        require(old <= l.activeSeq || LibLedger.isVetoed(slot), "ledger: ring full");
        if (old != 0 && old == l.activeSeq) LibLedger.keepActive(slot);
        uint256 d = LibLedger.delay();
        LibLedger.Root memory r = LibLedger.Root(
            h.tree,
            h.charged,
            h.credited,
            h.x402Booked,
            h.count,
            h.cutoff,
            uint40(block.timestamp),
            uint40(epochId),
            uint64(seq)
        );
        LibLedger.layout().ring[seq % LibLedger.RING] = r;
        emit LedgerRootAccepted(
            epochId, seq, h.tree, h.charged, h.credited, h.x402Booked, h.count, h.cutoff, block.timestamp + d
        );
        // Test chains: activate now unless vetoed or a money check fails; else it waits.
        if (d == 0) LibLedgerActivationOps.activate(uint64(seq), false);
    }

    /// The cap's base: the newest root below `seq` not vetoed, else the active
    /// one (challengeLimit's base). From the active root alone, roots nobody
    /// activates would bank the cap (adversarial 2026-12-10 AE-1).
    function _capBase(LibLedger.Layout storage l, LibLedger.Root storage a, uint256 seq)
        private
        view
        returns (LibLedger.Root storage)
    {
        uint256 lo = seq > LibLedger.RING ? seq - LibLedger.RING : 0;
        for (uint256 s = seq - 1; s > lo && s > l.activeSeq; --s) {
            LibLedger.Root storage p = l.ring[s % LibLedger.RING];
            if (p.seq == s && !LibLedger.isVetoed(p)) return p;
        }
        return a;
    }

    /// Increases only: a pending base may sit above an honest root that undercuts it.
    function _up(uint256 x, uint256 y) private pure returns (uint256) {
        return x > y ? x - y : 0;
    }
}
