// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

contract ProxyDataBuilder {
    function getConstructData() public pure returns (bytes memory) {
        return abi.encodeWithSelector(
            bytes4(keccak256("proxyConstructor(string,uint256,string,string,address,uint256)")),
            "ETH",
            1,
            "Telegraph",
            "MSG",
            address(0x0000000000000000000000000000000000000000),
            1 wei
        );
    }
}
