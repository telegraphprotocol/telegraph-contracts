// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Script.sol";
import "forge-std/console.sol";
import "../evm/interfaces/diamond/IDiamondCut.sol";
import "../evm/interfaces/diamond/IDiamondLoupe.sol";
import "../evm/interfaces/diamond/IERC173.sol";
import "../evm/facets/core/DiamondProxyInit.sol";

/// Owner only: deploys DiamondABI and DiamondProxyInit, then one empty cut points the EIP-1967 slot at the stub.
contract SetDiamondProxyAbi is Script {
    string internal constant STUB_ARTIFACT = "out/DiamondABI.sol/DiamondABI.json";

    function run() external returns (address stub, address init) {
        address diamond = vm.envAddress("DIAMOND_ADDRESS");
        (stub, init) = set(diamond, vm.envOr("ABI_STUB", address(0)), vm.envOr("REPLACE_STUB", address(0)));
    }

    function set(address diamond, address stub, address replace) public returns (address, address init) {
        require(IERC173(diamond).owner() == msg.sender, "SetDiamondProxyAbi: signer is not the owner");
        bytes memory runtime = vm.getDeployedCode("DiamondABI.sol:DiamondABI");
        require(
            stub == address(0) || keccak256(stub.code) == keccak256(runtime),
            "SetDiamondProxyAbi: ABI_STUB is not this DiamondABI"
        );
        address cur = address(uint160(uint256(vm.load(diamond, EIP1967_IMPLEMENTATION_SLOT))));
        if (cur != address(0) && cur == stub) {
            console.log("slot already points at", stub);
            return (stub, address(0));
        }
        require(
            cur == address(0) || cur == replace,
            "SetDiamondProxyAbi: slot holds another address (set REPLACE_STUB to it)"
        );
        // The stub must have exactly the routed selectors: each one dispatches (zero args decode), and nothing else.
        address probe = deployCode("DiamondABI.sol:DiamondABI");
        IDiamondLoupe.Facet[] memory fs = IDiamondLoupe(diamond).facets();
        uint256 n;
        for (uint256 i; i < fs.length; i++) {
            for (uint256 j; j < fs[i].functionSelectors.length; j++) {
                (bool ok,) = probe.staticcall(abi.encodePacked(fs[i].functionSelectors[j], new bytes(4096)));
                require(
                    ok,
                    string.concat(
                        "SetDiamondProxyAbi: stub lacks ", vm.toString(abi.encodePacked(fs[i].functionSelectors[j]))
                    )
                );
                n++;
            }
        }
        string[] memory sigs = vm.parseJsonKeys(vm.readFile(STUB_ARTIFACT), ".methodIdentifiers");
        for (uint256 k; k < sigs.length; k++) {
            bytes4 sel = bytes4(keccak256(bytes(sigs[k])));
            bool routed;
            for (uint256 i; i < fs.length && !routed; i++) {
                for (uint256 j; j < fs[i].functionSelectors.length && !routed; j++) {
                    routed = fs[i].functionSelectors[j] == sel;
                }
            }
            require(
                routed, string.concat("SetDiamondProxyAbi: stub has ", sigs[k], ", which the diamond does not route")
            );
        }
        console.log("live selectors in the stub:", n);

        vm.startBroadcast();
        if (stub == address(0)) stub = deployCode("DiamondABI.sol:DiamondABI");
        init = address(new DiamondProxyInit());
        IDiamondCut(diamond)
            .diamondCut(new IDiamondCut.FacetCut[](0), init, abi.encodeCall(DiamondProxyInit.init, (stub)));
        vm.stopBroadcast();

        require(
            address(uint160(uint256(vm.load(diamond, EIP1967_IMPLEMENTATION_SLOT)))) == stub,
            "SetDiamondProxyAbi: slot not set"
        );
        console.log("DiamondABI:", stub);
        console.log("DiamondProxyInit:", init);
        return (stub, init);
    }
}
