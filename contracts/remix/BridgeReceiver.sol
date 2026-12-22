// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

/**
 * @title BridgeReceiver
 * @notice Deploy on the DESTINATION chain (e.g. Avalanche Fuji when bridging from Sepolia).
 *        Telegraph validators will call portMessage() when your bridge message is delivered.
 *        Verify on Sepolia/Fuji and use this address as "destination" when calling
 *        the Diamond's outboundMessage() from the origin chain.
 *
 * Remix: Compile with 0.8.4+, deploy, verify on blockscout/snowtrace.
 * Testnet Diamond (Sepolia): 0x95DAB2159770d2877493Bd13A25BBf2701e989fE
 * Testnet Diamond (Fuji):    0xFB06c12A6FB8f057D6cbEA5817A3D2C0649040A2
 */

struct OnChainData {
    address[] addresses;
    uint256[] integers;
    string[] strings;
    bool[] bools;
}

interface IPort {
    function depositGas(uint256 amount) external payable;
}

contract BridgeReceiver {
    address public lastSender;
    string public lastStartChain;
    uint256 public callCount;

    address[] public lastAddresses;
    uint256[] public lastIntegers;
    string[] public lastStrings;
    bool[] public lastBools;

    event BridgeMessageReceived(address indexed sender, string startChain);
    event GasDeposited(address indexed diamond, uint256 amount);

    /// @notice Deposit msg.value as gas on the Diamond on this chain. Call this on the DESTINATION chain so this contract has gas balance for relay delivery. Use the same contract address as "sender" when sending from origin.
    function depositGasOnDiamond(address diamond) external payable {
        require(msg.value > 0, "Send value > 0");
        IPort(diamond).depositGas{value: msg.value}(msg.value);
        emit GasDeposited(diamond, msg.value);
    }

    /// @notice Called by the Telegraph Diamond (executeInboundMessage) when the bridge message is delivered.
    function portMessage(
        address sender,
        OnChainData calldata data,
        string calldata _startChain
    ) external {
        lastSender = sender;
        lastStartChain = _startChain;
        callCount++;

        delete lastAddresses;
        for (uint256 i = 0; i < data.addresses.length; i++) lastAddresses.push(data.addresses[i]);
        delete lastIntegers;
        for (uint256 i = 0; i < data.integers.length; i++) lastIntegers.push(data.integers[i]);
        delete lastStrings;
        for (uint256 i = 0; i < data.strings.length; i++) lastStrings.push(data.strings[i]);
        delete lastBools;
        for (uint256 i = 0; i < data.bools.length; i++) lastBools.push(data.bools[i]);

        emit BridgeMessageReceived(sender, _startChain);
    }

    /// @notice Read last received string (index 0) — useful to verify message payload.
    function getLastString0() external view returns (string memory) {
        return lastStrings.length > 0 ? lastStrings[0] : "";
    }
}
