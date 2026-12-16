// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./LibGasRefund.sol";
import "./LibParams.sol";
import "./LibProtocolFees.sol";

/// @title LibRevenue
/// @notice The USDC the protocol really collected, and its split (Ahmed,
/// 2026-11-05: 40% miners, 40% evaluators, 20% our validator). Each activated
/// ledger root splits what it collected: its charges and booked x402 payments,
/// and the direct jobs completed since the last activation (LibLedgerOps).
///
/// minerIn and evaluatorIn are lifetime totals. The entitlement roots can never
/// commit more than these (LibEntitlementPublishOps), and claims pay from them.
///
/// Own diamond storage slot. Append-only once deployed.
library LibRevenue {
    bytes32 internal constant POSITION = keccak256("telegraph.revenue.storage.v1");

    /// A completed direct job waiting for its period. One slot: 48 bits holds
    /// any job id and any price up to about $281M.
    struct QueuedJob {
        uint48 jobId;
        /// The miner the job was resolved to; the node maps it to a registration.
        address miner;
        uint48 usdc;
    }

    /// One settled epoch's split. One slot: 72 bits holds far more than the USDC
    /// supply, in base units.
    struct Period {
        uint40 epochId;
        uint72 usdc;
        uint72 toMiners;
        uint72 toEvaluators;
    }

    /// The jobs a period includes: queuedJobs[start, end).
    struct JobRange {
        uint128 start;
        uint128 end;
    }

    struct Layout {
        /// Epochs that took in USDC, in settlement order. The node allocates each
        /// exactly as it split here, whatever the split values are by then.
        Period[] periods;
        /// Every completed job, in completion order.
        QueuedJob[] queuedJobs;
        /// queuedJobs[0, jobsFolded) already belong to a period.
        uint256 jobsFolded;
        /// Job USDC not yet in a period.
        uint256 pendingJobUSDC;
        mapping(uint256 => JobRange) epochJobs;
        /// Unused since on-chain agent debt went with the ledger root: always 0.
        uint256 pendingRepaidUSDC;
        mapping(uint256 => uint256) periodRepaid;
        /// Lifetime USDC split to each class.
        uint256 minerIn;
        uint256 evaluatorIn;
        /// USDC split to miners and evaluators, not yet claimed or moved to the
        /// Treasury. A USDC obligation (LibEscrow.usdcObligations).
        uint256 unclaimed;
    }

    event JobSettlementQueued(uint256 indexed jobId, address indexed miner, uint256 usdc);
    event JobsFoldedIntoPeriod(uint256 indexed epochId, uint256 start, uint256 end, uint256 usdc);
    event RevenueSplit(
        uint256 indexed epochId, uint256 usdc, uint256 toMiners, uint256 toEvaluators, uint256 toValidator
    );

    function layout() internal pure returns (Layout storage l) {
        bytes32 position = POSITION;
        assembly {
            l.slot := position
        }
    }

    /// @notice Hold a completed job's USDC until the next settled epoch.
    function queueJob(uint256 jobId, address miner, uint256 usdc) internal {
        Layout storage l = layout();
        l.queuedJobs.push(QueuedJob({jobId: uint48(jobId), miner: miner, usdc: uint48(usdc)}));
        l.pendingJobUSDC += usdc;
        emit JobSettlementQueued(jobId, miner, usdc);
    }

    /// @notice Assign every job completed since the last settled epoch to
    /// `epochId`'s period and return their USDC.
    function foldJobs(uint256 epochId) internal returns (uint256 usdc) {
        Layout storage l = layout();
        uint256 end = l.queuedJobs.length;
        if (end == l.jobsFolded) return 0;
        usdc = l.pendingJobUSDC;
        l.epochJobs[epochId] = JobRange({start: uint128(l.jobsFolded), end: uint128(end)});
        emit JobsFoldedIntoPeriod(epochId, l.jobsFolded, end, usdc);
        l.jobsFolded = end;
        if (usdc != 0) LibGasRefund.noteCleared(1);
        l.pendingJobUSDC = 0;
    }

    /// @notice Split a period's USDC. The validator takes the rest, so the three
    /// shares always sum to `usdc` and rounding dust goes to it.
    function split(uint256 epochId, uint256 usdc) internal {
        if (usdc == 0) return;
        require(epochId <= type(uint40).max && usdc <= type(uint72).max, "period out of range");
        LibParams.Params memory p = LibParams.get();
        uint256 toEvaluators = (usdc * p.evaluatorBps) / 10000;
        uint256 toMiners = (usdc * (10000 - uint256(p.validatorBps) - p.evaluatorBps)) / 10000;
        uint256 toValidator = usdc - toMiners - toEvaluators;

        Layout storage l = layout();
        l.periods.push(Period(uint40(epochId), uint72(usdc), uint72(toMiners), uint72(toEvaluators)));
        l.minerIn += toMiners;
        l.evaluatorIn += toEvaluators;
        l.unclaimed += toMiners + toEvaluators;
        LibProtocolFees.accrue(toValidator);
        emit RevenueSplit(epochId, usdc, toMiners, toEvaluators, toValidator);
    }
}
