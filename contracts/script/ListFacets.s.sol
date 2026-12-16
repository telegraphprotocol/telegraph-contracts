// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Script.sol";
import "forge-std/console.sol";
import "../evm/interfaces/diamond/IDiamondLoupe.sol";

/**
 * @title ListFacets
 * @notice Utility script to list all facets and their function selectors in a Diamond
 */
contract ListFacets is Script {
    function run() external {
        // Get Diamond address from environment
        address diamondAddress = vm.envOr("DIAMOND_ADDRESS", address(0));
        if (diamondAddress == address(0)) {
            console.log("Error: DIAMOND_ADDRESS not set");
            console.log("Usage: export DIAMOND_ADDRESS=<address>");
            console.log("Then run: forge script script/ListFacets.s.sol:ListFacets");
            return;
        }

        console.log("=== Diamond Facet Information ===");
        console.log("Diamond address:", diamondAddress);
        console.log("");

        // Query facets through Diamond
        IDiamondLoupe diamond = IDiamondLoupe(diamondAddress);
        
        // Get all facets
        IDiamondLoupe.Facet[] memory facets = diamond.facets();
        
        console.log("Total facets:", facets.length);
        console.log("");

        for (uint256 i = 0; i < facets.length; i++) {
            console.log("Facet", i + 1, ":");
            console.log("  Address:", facets[i].facetAddress);
            console.log("  Function selectors:", facets[i].functionSelectors.length);
            
            for (uint256 j = 0; j < facets[i].functionSelectors.length; j++) {
                console.log("    -", vm.toString(facets[i].functionSelectors[j]));
            }
            console.log("");
        }

        // Get facet addresses
        address[] memory facetAddresses = diamond.facetAddresses();
        console.log("=== Facet Addresses ===");
        for (uint256 i = 0; i < facetAddresses.length; i++) {
            console.log("Facet", i + 1, ":", facetAddresses[i]);
        }
    }
}

