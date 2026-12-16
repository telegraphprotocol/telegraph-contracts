// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Script.sol";
import "forge-std/console.sol";
import "../evm/facets/JobFacet.sol";
import "../evm/facets/ViewFacet.sol";
import "../evm/interfaces/OnChainData.sol";

contract CreateJobOnchain is Script {
    function run() external {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        address diamondAddress = 0xC1E12f56594E212c38cBa5F8123161062Fd1c021;

        vm.startBroadcast(deployerPrivateKey);

        bytes32 intentId = keccak256("CHAT_COMPLETION"); // createJob takes canonical intents by name hash
        OnChainData memory params = OnChainData({
            addresses: new address[](0),
            integers: new uint256[](0),
            strings: new string[](0),
            bools: new bool[](0)
        });

        // Jobs are paid from the wallet: allow the diamond up to 10 USDC.
        IERC20(ViewFacet(diamondAddress).usdcToken()).approve(diamondAddress, 10_000_000);
        uint256 jobId = JobFacet(diamondAddress).createJob(intentId, params, address(0));
        console.log("Created job:", jobId);

        vm.stopBroadcast();
    }
}