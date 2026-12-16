// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibRevenue.sol";
import "./LibMinerBond.sol";
import "./LibLedger.sol";
import "./LibProtocolFees.sol";

/// @title LibEscrow
/// @notice The USDC the diamond owes others (usdcObligations), read by the
///         rescue bound, the USDC token setter and ledger activation.
library LibEscrow {
    /// @notice USDC the diamond holds on someone else's behalf and may never pay out
    ///         to anyone but them.
    /// @dev `rescueERC20` refuses to touch this, which is what stops an owner-gated
    ///      rescue from becoming a drain of user funds.
    function usdcObligations(DiamondStorage.AppStorage storage ds) internal view returns (uint256) {
        LibRevenue.Layout storage r = LibRevenue.layout();
        // Escrow under the active ledger root, budgets locked in Funded jobs,
        // job USDC waiting for a ledger activation, what was split and not yet
        // claimed, what the Treasury is owed, and bonds held or released but
        // not withdrawn.
        return LibLedger.escrowLiability() + ds.totalJobBudget + r.pendingJobUSDC + r.unclaimed
            + LibProtocolFees.layout().owed + LibMinerBond.layout().total;
    }
}
