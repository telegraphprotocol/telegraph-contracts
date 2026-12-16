// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../interfaces/IDestinationContract.sol";
import "../interfaces/OnChainData.sol";

contract TestApp is IDestinationContract {
    address public lastSender;
    string public lastStartChain;
    uint256 public messageCount;
    
    // Store last data received
    address[] public lastAddresses;
    uint256[] public lastIntegers;
    string[] public lastStrings;
    bool[] public lastBools;

    function portMessage(
        address sender,
        OnChainData memory data,
        string memory _startChain
    ) external override {
        lastSender = sender;
        lastStartChain = _startChain;
        messageCount++;
        
        lastAddresses = data.addresses;
        lastIntegers = data.integers;
        lastStrings = data.strings;
        lastBools = data.bools;
    }
}