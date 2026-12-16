// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Script.sol";
import "forge-std/console.sol";
import "../evm/Port.sol";

/// @notice Simple cross-chain message emit script for testing Telegraph bridging.
/// Emits a BridgeSwapOutData event via CrossChainFacet.outboundMessage.
contract EmitBridgeRequest is Script {
    function run() external {
        // Use env PRIVATE_KEY if set, otherwise default Anvil rich account
        uint256 pk = vm.envOr("PRIVATE_KEY", uint256(0));
        if (pk == 0) {
            pk = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;
        }

        address portAddress = vm.envAddress("PORT_ADDRESS");
        address destination = vm.envAddress("DESTINATION_CONTRACT");

        // Destination chain name (e.g. "Local-Chain-2"); default if not set
        string memory endChain;
        try vm.envString("END_CHAIN_NAME") returns (string memory v) {
            endChain = v;
        } catch {
            endChain = "Local-Chain-2";
        }

        console.log("Using Port (Diamond) at:", portAddress);
        console.log("Destination contract:", destination);
        console.log("End chain name:", endChain);

        vm.startBroadcast(pk);

        PortContract port = PortContract(payable(portAddress));

        // Message for bridge test: user can set BRIDGE_MESSAGE env, otherwise default
        string memory bridgeMessage;
        try vm.envString("BRIDGE_MESSAGE") returns (string memory v) {
            bridgeMessage = bytes(v).length > 0 ? v : "Hello from bridge test";
        } catch {
            bridgeMessage = "Hello from bridge test";
        }

        // Build OnChainData payload; strings[0] is the verifiable message for the test
        OnChainData memory data = OnChainData({
            addresses: new address[](0),
            integers: new uint256[](3),
            strings: new string[](2),
            bools: new bool[](2)
        });

        data.integers[0] = 700000000000000000; // 0.7
        data.integers[1] = 100;               // max tokens
        data.integers[2] = 900000000000000000; // 0.9
        data.strings[0] = bridgeMessage;
        data.strings[1] = "cross-chain hello";
        data.bools[0] = false;
        data.bools[1] = false;

        address sender = msg.sender;
        console.log("Sending outboundMessage from:", sender);

        port.outboundMessage(sender, destination, data, endChain);

        console.log("Bridge outboundMessage emitted.");
        vm.stopBroadcast();
    }
}

