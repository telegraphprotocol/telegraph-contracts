// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Script.sol";
import "forge-std/console.sol";

/// For a diamond whose owner is a Safe: a script writes what the Safe must
/// sign instead of sending it (mainnet-runbook 6.1). One Safe Transaction
/// Builder file per Safe transaction, executed in file order; a file with
/// several calls is one Safe transaction (the Builder batches them).
abstract contract SafeTx is Script {
    function _safeFile(string memory path, address safe, address to, bytes[] memory calls) internal {
        string memory txs;
        for (uint256 i = 0; i < calls.length; i++) {
            txs = string.concat(
                txs,
                i == 0 ? "" : ",",
                '{"to":"',
                vm.toString(to),
                '","value":"0","data":"',
                vm.toString(calls[i]),
                '","contractMethod":null,"contractInputsValues":null}'
            );
            console.log("Safe call", i, "to", to);
            console.logBytes(calls[i]);
        }
        vm.writeFile(
            path,
            string.concat(
                '{"version":"1.0","chainId":"',
                vm.toString(block.chainid),
                '","createdAt":',
                vm.toString(block.timestamp * 1000),
                ',"meta":{"name":"',
                path,
                '","description":"","txBuilderVersion":"1.16.5","createdFromSafeAddress":"',
                vm.toString(safe),
                '","createdFromOwnerAddress":""},"transactions":[',
                txs,
                "]}"
            )
        );
        console.log("Safe transaction file:", path);
    }
}
