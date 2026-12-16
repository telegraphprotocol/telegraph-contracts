// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Script.sol";
import "../evm/facets/AdminImportFacet.sol";
import "../evm/interfaces/diamond/IDiamondCut.sol";
import "../evm/interfaces/diamond/IDiamondLoupe.sol";
import "./FacetSelectors.sol";

interface IPrefixKind {
    function prefixKind(string calldata prefix) external view returns (uint8);
}

interface IWasmSource {
    function getWasm(uint256 registrationId)
        external
        view
        returns (address, bytes32, bytes32, string memory, string memory, bool, uint256, address, string memory);
}

/**
 * @title AdminImport
 * @notice Routes AdminImportFacet on a live diamond (Add only) and builds the
 *         importWasms calldata from another diamond's records.
 *
 * Usage (link the diamond's deployed LibEntityRegistryOps and LibMinerRegistryOps):
 *   PRIVATE_KEY=0x... DIAMOND_ADDRESS=0x... forge script script/AdminImport.s.sol --sig "cut()" \
 *     --libraries evm/libraries/LibEntityRegistryOps.sol:LibEntityRegistryOps:0x... \
 *     --libraries evm/libraries/LibMinerRegistryOps.sol:LibMinerRegistryOps:0x... \
 *     --rpc-url "$RPC" --broadcast --slow --skip-simulation --gas-estimate-multiplier 110
 *   DIAMOND_ADDRESS=0x... SOURCE_DIAMOND=0x... WASM_IDS=39,41,43 forge script script/AdminImport.s.sol --sig "wasmCalldata()" --rpc-url "$RPC"
 * SENDER=0x... instead of PRIVATE_KEY: an unlocked account (an anvil fork).
 * The calldata goes to the diamond with cast estimate, then cast send.
 */
contract AdminImport is Script {
    function cut() external {
        address diamond = vm.envAddress("DIAMOND_ADDRESS");
        uint256 pk = vm.envOr("PRIVATE_KEY", uint256(0));
        if (pk != 0) vm.startBroadcast(pk);
        else vm.startBroadcast(vm.envAddress("SENDER"));
        address facet = address(new AdminImportFacet());
        IDiamondCut(diamond).diamondCut(addOnlyCut(diamond, facet), address(0), "");
        vm.stopBroadcast();
        console.log("AdminImportFacet", facet);
    }

    /// The facet's selectors, Added; stops if any is routed already.
    function addOnlyCut(address diamond, address facet) public view returns (IDiamondCut.FacetCut[] memory cuts) {
        bytes4[] memory s = selectors();
        for (uint256 i = 0; i < s.length; i++) {
            require(IDiamondLoupe(diamond).facetAddress(s[i]) == address(0), "AdminImport: selector already routed");
        }
        cuts = new IDiamondCut.FacetCut[](1);
        cuts[0] = IDiamondCut.FacetCut(facet, IDiamondCut.FacetCutAction.Add, s);
    }

    function selectors() public pure returns (bytes4[] memory) {
        return FacetSelectors.getAdminImportSelectors();
    }

    /// importWasms for SOURCE_DIAMOND's active records WASM_IDS, in that order.
    /// Stops on a record whose intent is not a prefix on DIAMOND_ADDRESS.
    function wasmCalldata() external view returns (bytes memory data) {
        IWasmSource src = IWasmSource(vm.envAddress("SOURCE_DIAMOND"));
        IPrefixKind target = IPrefixKind(vm.envAddress("DIAMOND_ADDRESS"));
        uint256[] memory ids = vm.envUint("WASM_IDS", ",");
        AdminImportFacet.WasmImport[] memory w = new AdminImportFacet.WasmImport[](ids.length);
        for (uint256 i = 0; i < ids.length; i++) {
            (
                address author,,
                bytes32 h,
                string memory url,
                string memory intent,
                bool active,,
                address fee,
                string memory run
            ) = src.getWasm(ids[i]);
            require(
                author != address(0) && active, string.concat("AdminImport: no active record ", vm.toString(ids[i]))
            );
            require(target.prefixKind(intent) != 0, string.concat("AdminImport: not a prefix on the target: ", intent));
            w[i] = AdminImportFacet.WasmImport(author, h, url, intent, fee, run);
        }
        data = abi.encodeCall(AdminImportFacet.importWasms, (w));
        console.logBytes(data);
    }
}
