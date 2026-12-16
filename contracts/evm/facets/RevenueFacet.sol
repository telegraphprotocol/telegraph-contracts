// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/LibRevenue.sol";
import "../libraries/LibParams.sol";
import "../libraries/DiamondStorage.sol";

/// @title RevenueFacet
/// @notice Views of the USDC the protocol collected and how it was split
/// (LibRevenue), which the node builds the entitlement roots from. The charge
/// limits moved to LedgerFacet.
contract RevenueFacet {
    // Emitted while a ledger root activates or a job completes; declared here
    // so they stay in this facet's ABI.
    event JobSettlementQueued(uint256 indexed jobId, address indexed miner, uint256 usdc);
    event JobsFoldedIntoPeriod(uint256 indexed epochId, uint256 start, uint256 end, uint256 usdc);
    event RepaidDebtFoldedIntoPeriod(uint256 indexed epochId, uint256 usdc);
    event RevenueSplit(
        uint256 indexed epochId, uint256 usdc, uint256 toMiners, uint256 toEvaluators, uint256 toValidator
    );

    /// A job in a settlement period.
    struct PeriodJob {
        uint256 jobId;
        address miner;
        uint256 usdc;
    }

    /// @notice Lifetime USDC split to each class, and what is still unclaimed.
    function revenuePools() external view returns (uint256 minerIn, uint256 evaluatorIn, uint256 unclaimed) {
        LibRevenue.Layout storage l = LibRevenue.layout();
        return (l.minerIn, l.evaluatorIn, l.unclaimed);
    }

    /// @notice Of each intent's evaluator share, the adapter's part in basis points.
    function adapterBps() external view returns (uint256) {
        return LibParams.get().adapterBps;
    }

    /// @notice How many periods have taken in USDC.
    function periodCount() external view returns (uint256) {
        return LibRevenue.layout().periods.length;
    }

    /// @notice The `index`-th period in settlement order, and how it split.
    function periodAt(uint256 index)
        external
        view
        returns (uint256 epochId, uint256 usdc, uint256 toMiners, uint256 toEvaluators)
    {
        LibRevenue.Period storage p = LibRevenue.layout().periods[index];
        return (p.epochId, p.usdc, p.toMiners, p.toEvaluators);
    }

    /// @notice The direct jobs `epochId`'s period includes.
    function periodJobs(uint256 epochId) external view returns (PeriodJob[] memory jobs) {
        LibRevenue.Layout storage l = LibRevenue.layout();
        LibRevenue.JobRange memory r = l.epochJobs[epochId];
        jobs = new PeriodJob[](r.end - r.start);
        for (uint256 i = r.start; i < r.end; i++) {
            LibRevenue.QueuedJob storage q = l.queuedJobs[i];
            jobs[i - r.start] = PeriodJob({jobId: q.jobId, miner: q.miner, usdc: q.usdc});
        }
    }

    /// @notice The repaid agent debt `epochId`'s period took in. Always 0 on a
    /// ledger diamond (no on-chain debt); kept because the node reads it.
    function periodRepaidUSDC(uint256 epochId) external view returns (uint256) {
        return LibRevenue.layout().periodRepaid[epochId];
    }

    /// @notice Completed jobs' USDC not yet in a period.
    function pendingJobUSDC() external view returns (uint256) {
        return LibRevenue.layout().pendingJobUSDC;
    }

    /// @notice Repaid agent debt not yet in a period. Always 0 on a ledger diamond.
    function pendingRepaidUSDC() external view returns (uint256) {
        return LibRevenue.layout().pendingRepaidUSDC;
    }
}
