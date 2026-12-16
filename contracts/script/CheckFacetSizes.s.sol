// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Script.sol";
import "forge-std/console.sol";

// Import facets one at a time to check sizes
import {ERC20Facet} from "../evm/facets/ERC20Facet.sol";
import {AdminFacet} from "../evm/facets/AdminFacet.sol";
import {CrossChainFacet} from "../evm/facets/CrossChainFacet.sol";
import {GasFacet} from "../evm/facets/GasFacet.sol";
import {SignerFacet} from "../evm/facets/SignerFacet.sol";
import {RewardFacet} from "../evm/facets/RewardFacet.sol";
import {ViewFacet} from "../evm/facets/ViewFacet.sol";
import {Diamond} from "../evm/facets/core/Diamond.sol";
import {DiamondLoupeFacet} from "../evm/facets/core/DiamondLoupeFacet.sol";

/**
 * @title CheckFacetSizes
 * @notice Script to check if Diamond facets are within EVM code size limit
 * @dev Each facet should be under 24,576 bytes (0x6000)
 */
contract CheckFacetSizes is Script {
    uint256 constant MAX_CONTRACT_SIZE = 24576; // 0x6000
    
    function run() external {
        console.log("=== Diamond Facet Size Check ===");
        console.log("EVM Contract Size Limit:", MAX_CONTRACT_SIZE, "bytes");
        console.log("");
        
        // Check all facets
        checkContractSize("ERC20Facet", type(ERC20Facet).creationCode);
        checkContractSize("AdminFacet", type(AdminFacet).creationCode);
        checkContractSize("CrossChainFacet", type(CrossChainFacet).creationCode);
        checkContractSize("GasFacet", type(GasFacet).creationCode);
        checkContractSize("SignerFacet", type(SignerFacet).creationCode);
        checkContractSize("RewardFacet", type(RewardFacet).creationCode);
        checkContractSize("ViewFacet", type(ViewFacet).creationCode);
        
        console.log("=== Diamond Core Contracts ===");
        console.log("");
        checkContractSize("Diamond", type(Diamond).creationCode);
        checkContractSize("DiamondLoupeFacet", type(DiamondLoupeFacet).creationCode);
        
        console.log("=== Summary ===");
        console.log("Note: The old PortContract is still over the limit.");
        console.log("This is expected - it will be replaced by the Diamond pattern.");
        console.log("Each facet above should be under 24KB limit.");
    }
    
    function checkContractSize(string memory contractName, bytes memory creationCode) internal pure {
        uint256 size = creationCode.length;
        bool withinLimit = size <= MAX_CONTRACT_SIZE;
        uint256 remaining = size > MAX_CONTRACT_SIZE ? 0 : MAX_CONTRACT_SIZE - size;
        uint256 overLimit = size > MAX_CONTRACT_SIZE ? size - MAX_CONTRACT_SIZE : 0;
        
        console.log("Contract:", contractName);
        console.log("  Size:", size, "bytes");
        console.log("  Limit:", MAX_CONTRACT_SIZE, "bytes");
        
        if (withinLimit) {
            console.log("  Status: PASS - Within limit");
            console.log("  Remaining:", remaining, "bytes");
            console.log("  Usage:", (size * 100) / MAX_CONTRACT_SIZE, "%");
        } else {
            console.log("  Status: FAIL - Exceeds limit");
            console.log("  Over limit by:", overLimit, "bytes");
            console.log("  Usage:", (size * 100) / MAX_CONTRACT_SIZE, "%");
        }
        console.log("");
    }
}

