// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./OnChainData.sol";

interface ISubnetReceiverContract {
    function subnetMessage(
        uint256 id,
        bool success,
        OnChainData calldata response,
        string calldata errorMessage
    ) external;
}

