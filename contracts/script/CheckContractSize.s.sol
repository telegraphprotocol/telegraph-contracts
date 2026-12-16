// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Script.sol";
import "forge-std/console.sol";
import "../evm/Port.sol";

/**
 * @title CheckContractSize
 * @notice Script to check if contracts are within EVM code size limit
 * @dev EVM has a contract size limit of 24,576 bytes (0x6000)
 */
contract CheckContractSize is Script {
    // EVM contract size limit in bytes
    uint256 constant MAX_CONTRACT_SIZE = 24576; // 0x6000
    
    function run() external {
        console.log("=== Contract Size Check ===");
        console.log("EVM Contract Size Limit:", MAX_CONTRACT_SIZE, "bytes");
        console.log("");
        
        // Check PortContract implementation
        checkContractSize("PortContract", type(PortContract).creationCode);
        
        // Check Proxy contract if needed
        // Uncomment if you want to check Proxy as well
        // checkContractSize("TelegraphUpgradeableProxy", type(TelegraphUpgradeableProxy).creationCode);
    }
    
    /**
     * @notice Check the size of a contract's bytecode
     * @param contractName Name of the contract for display
     * @param creationCode The creation bytecode of the contract
     */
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
    
    /**
     * @notice Check deployed contract size at an address
     * @param contractName Name of the contract for display
     * @param contractAddress Address of the deployed contract
     */
    function checkDeployedContractSize(string memory contractName, address contractAddress) internal view {
        uint256 codeSize;
        assembly {
            codeSize := extcodesize(contractAddress)
        }
        
        bool withinLimit = codeSize <= MAX_CONTRACT_SIZE;
        uint256 remaining = codeSize > MAX_CONTRACT_SIZE ? 0 : MAX_CONTRACT_SIZE - codeSize;
        uint256 overLimit = codeSize > MAX_CONTRACT_SIZE ? codeSize - MAX_CONTRACT_SIZE : 0;
        
        console.log("Deployed Contract:", contractName);
        console.log("  Address:", contractAddress);
        console.log("  Size:", codeSize, "bytes");
        console.log("  Limit:", MAX_CONTRACT_SIZE, "bytes");
        
        if (withinLimit) {
            console.log("  Status: PASS - Within limit");
            console.log("  Remaining:", remaining, "bytes");
            console.log("  Usage:", (codeSize * 100) / MAX_CONTRACT_SIZE, "%");
        } else {
            console.log("  Status: FAIL - Exceeds limit");
            console.log("  Over limit by:", overLimit, "bytes");
            console.log("  Usage:", (codeSize * 100) / MAX_CONTRACT_SIZE, "%");
        }
        console.log("");
    }
}

/**
 * @title CheckDeployedContractSize
 * @notice Script to check size of already deployed contracts
 */
contract CheckDeployedContractSize is Script {
    uint256 constant MAX_CONTRACT_SIZE = 24576;
    
    function run() external {
        // Get contract address from environment
        address portAddress = vm.envOr("PORT_ADDRESS", address(0));
        
        if (portAddress == address(0)) {
            console.log("=== Deployed Contract Size Check ===");
            console.log("Error: PORT_ADDRESS not set");
            console.log("Usage: export PORT_ADDRESS=<address>");
            console.log("Then run: forge script script/CheckContractSize.s.sol:CheckDeployedContractSize");
            return;
        }
        
        console.log("=== Deployed Contract Size Check ===");
        console.log("EVM Contract Size Limit:", MAX_CONTRACT_SIZE, "bytes");
        console.log("");
        
        // Check the deployed contract size
        uint256 codeSize;
        assembly {
            codeSize := extcodesize(portAddress)
        }
        
        bool withinLimit = codeSize <= MAX_CONTRACT_SIZE;
        uint256 remaining = codeSize > MAX_CONTRACT_SIZE ? 0 : MAX_CONTRACT_SIZE - codeSize;
        uint256 overLimit = codeSize > MAX_CONTRACT_SIZE ? codeSize - MAX_CONTRACT_SIZE : 0;
        
        console.log("Deployed Contract: PortContract");
        console.log("  Address:", portAddress);
        console.log("  Size:", codeSize, "bytes");
        console.log("  Limit:", MAX_CONTRACT_SIZE, "bytes");
        
        if (withinLimit) {
            console.log("  Status: PASS - Within limit");
            console.log("  Remaining:", remaining, "bytes");
            console.log("  Usage:", (codeSize * 100) / MAX_CONTRACT_SIZE, "%");
        } else {
            console.log("  Status: FAIL - Exceeds limit");
            console.log("  Over limit by:", overLimit, "bytes");
            console.log("  Usage:", (codeSize * 100) / MAX_CONTRACT_SIZE, "%");
            console.log("");
            console.log("Note: Use --disable-code-size-limit flag when deploying");
        }
        console.log("");
    }
}

