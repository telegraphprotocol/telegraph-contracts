// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";

/// Job records in a ring of reused storage slots. On Sepolia's pricing
/// (Glamsterdam) a new slot costs ~111k gas and an update ~12k, so a job no
/// longer writes eight new slots: jobId's record lives in ring[jobId % SIZE],
/// overwritten by the job SIZE later and never cleared. Every job's state stays
/// readable through four status bits (written once it leaves Funded; a new
/// status word every 64 jobs); its record while it is in the ring, and in its
/// events afterwards (JobCreated: price and fee; JobTerminal / JobOutput).
/// FROZEN: Job, SIZE and the order of Layout's fields (Job[SIZE] is followed by
/// more fields). JobState may gain members up to MAX_STATES (JobRing.t.sol).
library LibJobRing {
    uint256 internal constant SIZE = 4096;
    /// JobState + 1 must fit a job's 4 status bits (0 = never created).
    uint256 internal constant MAX_STATES = 15;
    bytes32 internal constant SLOT = keccak256("telegraph.jobs.ring.v1");

    struct Layout {
        DiamondStorage.Job[SIZE] ring;
        bytes32[SIZE] outputs; // the answer's hash once resolved
        mapping(uint256 => uint256) status; // 4 bits a job: 0 none, else JobState + 1
    }

    function layout() internal pure returns (Layout storage l) {
        bytes32 s = SLOT;
        assembly {
            l.slot := s
        }
    }

    /// The slot jobId takes (LibJobOps.create frees it first if the job SIZE
    /// earlier still holds it).
    function at(uint256 jobId) internal view returns (DiamondStorage.Job storage j) {
        j = layout().ring[jobId % SIZE];
    }

    /// jobId's record; reverts once its slot holds a later job, or if it never existed.
    function live(uint256 jobId) internal view returns (DiamondStorage.Job storage j) {
        bool ok;
        (j, ok) = peek(jobId);
        require(ok, "no such job");
    }

    function peek(uint256 jobId) internal view returns (DiamondStorage.Job storage j, bool ok) {
        j = layout().ring[jobId % SIZE];
        ok = jobId < type(uint48).max && j.ringId == jobId + 1;
    }

    function setState(uint256 jobId, DiamondStorage.Job storage j, DiamondStorage.JobState s) internal {
        j.state = s;
        mapping(uint256 => uint256) storage st = layout().status;
        uint256 shift = (jobId % 64) * 4;
        st[jobId / 64] = (st[jobId / 64] & ~(uint256(15) << shift)) | ((uint256(uint8(s)) + 1) << shift);
    }

    /// One call's price: minerPayment when the job can pay several (it took
    /// maxBudget), else its whole budget (LibJobOps.create).
    function price(DiamondStorage.Job storage j) internal view returns (uint256) {
        return j.minerPayment != 0 ? j.minerPayment : j.budget;
    }

    /// 0 for a job never created, else its JobState + 1.
    function statusOf(uint256 jobId) internal view returns (uint256) {
        return (layout().status[jobId / 64] >> ((jobId % 64) * 4)) & 15;
    }
}
