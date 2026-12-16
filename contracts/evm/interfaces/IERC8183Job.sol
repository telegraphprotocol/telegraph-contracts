// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../interfaces/OnChainData.sol";

interface IERC8183Job {
    enum State { Funded, Terminal, Cancelled }

    struct Job {
        address agent;
        bytes32 intentId;
        address callback;
        uint256 budget;
        uint256 minerPayment;
        uint256 protocolFee;
        State state;
        uint256 createdAt;
    }

    event JobCreated(
        uint256 indexed jobId,
        address indexed agent,
        bytes32 intentId,
        address callback,
        uint256 miner,
        OnChainData params,
        uint256 budget, // what the job took (maxBudget, or the price): the job's record on chain is reused (LibJobRing)
        uint256 fee
    );
    event JobTerminal(uint256 indexed jobId, uint256 fee, uint256 minerPaid);
    /// The answer's hash and its miner: kept here for good, on chain only while
    /// the job's record is in the ring (JobFacet.getJobOutput).
    event JobOutput(uint256 indexed jobId, bytes32 outputHash, address miner);
    event JobCancelled(uint256 indexed jobId);
    event JobFailed(uint256 indexed jobId, uint8 reason);

    function createJob(
        bytes32 intentId,
        OnChainData calldata params,
        address callback
    ) external returns (uint256 jobId);

    function cancelJob(uint256 jobId) external;
    function getJob(uint256 jobId) external view returns (Job memory);
    function getJobOutput(uint256 jobId) external view returns (bytes32 outputHash);
    function jobsByAgent(address agent) external view returns (uint256[] memory);
}