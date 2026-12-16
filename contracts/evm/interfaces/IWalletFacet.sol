// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

interface IWalletFacet {
    function reimburseGas(address user, address payable node, uint256 gasCost) external;
}