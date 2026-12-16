// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;
import "forge-std/Script.sol";
import "forge-std/console.sol";
import "../evm/facets/JobFacet.sol";
import "../evm/facets/ViewFacet.sol";
import "../evm/interfaces/OnChainData.sol";

/// @notice Creates a test job via the diamond, using Solidity-level ABI encoding (not manual).
contract CreateTestJob is Script {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address diamond = vm.envAddress("DIAMOND_ADDRESS");
        bytes32 intentId = vm.envBytes32("INTENT_ID");

        vm.startBroadcast(pk);

        string[] memory strings = new string[](1);
        strings[0] = "ipfs://test-e2e-job";
        OnChainData memory params = OnChainData({
            addresses: new address[](0),
            integers: new uint256[](0),
            strings: strings,
            bools: new bool[](0)
        });

        // Jobs are paid from the wallet: allow the diamond up to 10 USDC.
        IERC20(ViewFacet(diamond).usdcToken()).approve(diamond, 10_000_000);
        uint256 jobId = JobFacet(diamond).createJob(intentId, params, address(0));
        console.log("Job created, jobId:", jobId);

        vm.stopBroadcast();
    }
}
