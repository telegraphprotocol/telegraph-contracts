// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

/**
 * @title BridgeSender
 * @notice Deploy on the ORIGIN chain (e.g. Sepolia when bridging to Fuji).
 *        Send only: calls Diamond outboundMessage(sender, destination, data, endChain).
 *        Use destination (BridgeReceiver address) as sender so gas deposited on destination via BridgeReceiver.depositGasOnDiamond is used for delivery.
 * End chain names: "Sepolia-ETH", "Avalanche-Fuji"
 */

struct OnChainData {
    address[] addresses;
    uint256[] integers;
    string[] strings;
    bool[] bools;
}

interface IPort {
    function outboundMessage(
        address sender,
        address destination,
        OnChainData calldata data,
        string calldata endChain
    ) external;
}

contract BridgeSender {
    event BridgeSent(address indexed diamond, address destination, string endChain);

    /// @notice Send a bridge message. No value needed. Ensure gas is deposited on DESTINATION chain via BridgeReceiver.depositGasOnDiamond(diamond){value: X} first.
    /// @param diamond Origin chain Diamond address
    /// @param destination BridgeReceiver address on the destination chain (same address used as sender so destination-side gas is used)
    /// @param message Payload string (data.strings[0])
    /// @param endChain Destination chain name (e.g. "Avalanche-Fuji")
    function send(
        address diamond,
        address destination,
        string calldata message,
        string calldata endChain
    ) external {
        string[] memory strs = new string[](1);
        strs[0] = message;
        OnChainData memory data = OnChainData({
            addresses: new address[](0),
            integers: new uint256[](0),
            strings: strs,
            bools: new bool[](0)
        });
        IPort(diamond).outboundMessage(destination, destination, data, endChain);
        emit BridgeSent(diamond, destination, endChain);
    }
}
