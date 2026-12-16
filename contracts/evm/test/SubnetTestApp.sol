// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../interfaces/ISubnetReceiverContract.sol";
import "../interfaces/OnChainData.sol";

/// @notice Simple receiver used in local tests for subnet inference.
/// Stores the last call data so off-chain scripts can verify delivery.
contract SubnetTestApp is ISubnetReceiverContract {
    uint256 public lastId;
    bool public lastSuccess;
    string public lastErrorMessage;
    uint256 public callCount;

    address[] public lastAddresses;
    uint256[] public lastIntegers;
    string[] public lastStrings;
    bool[] public lastBools;

    event SubnetMessageReceived(
        uint256 indexed id,
        bool success,
        string errorMessage
    );

    function subnetMessage(
        uint256 id,
        bool success,
        OnChainData calldata response,
        string calldata errorMessage
    ) external override {
        lastId = id;
        lastSuccess = success;
        lastErrorMessage = errorMessage;
        callCount++;

        // Copy arrays element-by-element to avoid calldata-to-storage copy issue
        uint256 addrLen = response.addresses.length;
        delete lastAddresses;
        for (uint256 i = 0; i < addrLen; i++) {
            lastAddresses.push(response.addresses[i]);
        }

        uint256 intLen = response.integers.length;
        delete lastIntegers;
        for (uint256 i = 0; i < intLen; i++) {
            lastIntegers.push(response.integers[i]);
        }

        uint256 strLen = response.strings.length;
        delete lastStrings;
        for (uint256 i = 0; i < strLen; i++) {
            lastStrings.push(response.strings[i]);
        }

        uint256 boolLen = response.bools.length;
        delete lastBools;
        for (uint256 i = 0; i < boolLen; i++) {
            lastBools.push(response.bools[i]);
        }

        emit SubnetMessageReceived(id, success, errorMessage);
    }
}

