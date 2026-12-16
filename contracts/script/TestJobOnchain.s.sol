// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Script.sol";
import "forge-std/console.sol";
import "../evm/facets/JobFacet.sol";
import "../evm/facets/ViewFacet.sol";
import "../evm/facets/SettlementFacet.sol";
import "../evm/interfaces/OnChainData.sol";

contract TestJobOnchain is Script {
    function run() external {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        address diamondAddress = vm.envAddress("DIAMOND_ADDRESS");

        vm.startBroadcast(deployerPrivateKey);

        // Jobs are paid from the wallet: allow the diamond up to 10 USDC.
        IERC20(ViewFacet(diamondAddress).usdcToken()).approve(diamondAddress, 10_000_000);

        // Create a job
        bytes32 intentId = keccak256("WEATHER_CHECK"); // createJob takes canonical intents only
        OnChainData memory empty;
        uint256 jobId = JobFacet(diamondAddress).createJob(intentId, empty, address(0));
        console.log("Created job:", jobId);

        // Read job state
        IERC8183Job.Job memory job = JobFacet(diamondAddress).getJob(jobId);
        console.log("Job state (0=Funded, 1=Terminal, 2=Cancelled):", uint8(job.state));
        console.log("Job budget:", job.budget);

        // Resolve the job with transitionToTerminal
        bytes32 outputHash = keccak256("test_output");
        address miner = 0x0000000000000000000000000000000000000001;
        OnChainData memory response; // empty response payload
        JobFacet(diamondAddress).transitionToTerminal(jobId, outputHash, miner, hex"", 0, response);
        console.log("Job resolved via transitionToTerminal!");

        // Verify final state
        job = JobFacet(diamondAddress).getJob(jobId);
        console.log("Job state after resolution:", uint8(job.state));

        vm.stopBroadcast();
    }
}