// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibBLSOps.sol";

/// @title LibQuorum
/// @notice The one quorum rule (whitepaper v2 E.4): a message counts only when
/// at least tau validators of the frozen active set signed it. submitEpoch and
/// transitionToTerminal both check it here, so the two cannot drift apart.
/// verify is linked (delegatecall), not inlined: copied into both its callers
/// it put LibSettlementOps over the EIP-7825 deploy limit under Glamsterdam
/// pricing (scripts/mainnet/check-deploy-gas.py).
library LibQuorum {
    /// tau = floor(2|V| / 3) + 1 over the frozen active set: 1 at |V| = 1, 43 at
    /// the |V| = 64 cap. Computed, never stored, so it can't be set wrong.
    function tau(DiamondStorage.AppStorage storage ds) internal view returns (uint256) {
        return ds.activeSet.length * 2 / 3 + 1;
    }

    /// Reverts unless `aggSig` is a BLS aggregate over `message` by at least tau
    /// members of the frozen active set. Bit i of `signerBitmap` is
    /// ds.activeSet[i], the set frozen at the last accepted submission.
    function verify(
        DiamondStorage.AppStorage storage ds,
        bytes32 message,
        bytes calldata aggSig,
        uint256 signerBitmap
    ) external view {
        // Bits at or above the set's length map to no validator, yet the count
        // below would include them, lifting signerCount past tau() with
        // phantom signers. So the bitmap is refused outright.
        uint256 setSize = ds.activeSet.length;
        require(signerBitmap >> setSize == 0, "signerBitmap has out-of-range bits");

        uint256 signerCount;
        for (uint256 x = signerBitmap; x != 0; x >>= 1) {
            signerCount += x & 1;
        }
        require(signerCount >= tau(ds), "below quorum threshold");

        // A seat whose validator withdrew mid-period stays in the frozen set
        // (no other bit moves) but can no longer sign: selecting it reverts
        // rather than quietly counting fewer signers than claimed.
        bytes[] memory pubkeys = new bytes[](signerCount);
        uint256 j;
        for (uint256 i = 0; i < setSize; i++) {
            if ((signerBitmap >> i) & 1 == 1) {
                address manager = ds.activeSet[i];
                require(ds.validatorsByManager[manager].active, "bitmap selects inactive validator");
                pubkeys[j++] = ds.validatorsByManager[manager].blsPubkey;
            }
        }
        // Through the linked LibBLSOps: the pairing code stays out of the callers.
        require(LibBLSOps.verifyAggregate(aggSig, message, pubkeys), "BLS aggregate verification failed");
    }
}
