// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Script.sol";
import "forge-std/console.sol";
import "../evm/Port.sol";

// Mock ERC20 token for testing
contract MockERC20 {
    mapping(address => uint256) private _balances;
    mapping(address => mapping(address => uint256)) private _allowances;
    uint256 private _totalSupply;
    string private _name;
    string private _symbol;
    uint8 private _decimals;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    constructor(string memory name_, string memory symbol_) {
        _name = name_;
        _symbol = symbol_;
        _decimals = 18;
    }

    function name() external view returns (string memory) { return _name; }
    function symbol() external view returns (string memory) { return _symbol; }
    function decimals() external view returns (uint8) { return _decimals; }
    function totalSupply() external view returns (uint256) { return _totalSupply; }

    function balanceOf(address account) external view returns (uint256) {
        return _balances[account];
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _balances[msg.sender] -= amount;
        _balances[to] += amount;
        emit Transfer(msg.sender, to, amount);
        return true;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        _allowances[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function allowance(address owner, address spender) external view returns (uint256) {
        return _allowances[owner][spender];
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(_allowances[from][msg.sender] >= amount, "Insufficient allowance");
        _allowances[from][msg.sender] -= amount;
        _balances[from] -= amount;
        _balances[to] += amount;
        emit Transfer(from, to, amount);
        return true;
    }

    function mint(address to, uint256 amount) external {
        _totalSupply += amount;
        _balances[to] += amount;
        emit Transfer(address(0), to, amount);
    }
}

contract SetupPort is Script {
    function run() external {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        vm.startBroadcast(deployerPrivateKey);

        // Get Port contract address from environment (required)
        address portAddress = vm.envAddress("PORT_ADDRESS");
        require(portAddress != address(0), "PORT_ADDRESS must be set");
        
        console.log("=== Port Contract Setup ===");
        console.log("Port contract address:", portAddress);

        // Verify contract exists at address
        uint256 codeSize;
        assembly {
            codeSize := extcodesize(portAddress)
        }
        require(codeSize > 0, "No contract code found at PORT_ADDRESS. Contract may not be deployed or anvil was restarted.");
        console.log("Contract code verified at address");

        // Get Port contract instance
        PortContract port = PortContract(payable(portAddress));

        // Get optional configuration from environment or use defaults
        address distributionContract = vm.envOr("DISTRIBUTION_CONTRACT", address(0));
        if (distributionContract == address(0)) {
            // Use deployer address as default distribution contract
            distributionContract = vm.addr(deployerPrivateKey);
            console.log("Using deployer address as distribution contract:", distributionContract);
        } else {
            console.log("Using provided distribution contract:", distributionContract);
        }

        // Fee configuration (with defaults)
        uint256 crossChainTaoFee = vm.envOr("CROSS_CHAIN_TAO_FEE", uint256(0.01 ether));
        uint256 subnetInferenceTaoFee = vm.envOr("SUBNET_INFERENCE_TAO_FEE", uint256(1 ether));
        uint256 defaultTaoFee = vm.envOr("DEFAULT_TAO_FEE", uint256(1 ether));

        console.log("\n=== Fee Configuration ===");
        console.log("Cross-chain TAO fee:", crossChainTaoFee);
        console.log("Subnet inference TAO fee:", subnetInferenceTaoFee);
        console.log("Default TAO fee:", defaultTaoFee);

        // Step 1: Set distribution contract
        console.log("\n=== Step 1: Setting Distribution Contract ===");
        port.authorize("setDistributionContract");
        port.setDistributionContract(distributionContract);
        console.log("Distribution contract set to:", distributionContract);

        // Step 2: Deploy TAO token
        console.log("\n=== Step 2: Deploying TAO Token ===");
        MockERC20 taoToken = new MockERC20("TAO", "TAO");
        console.log("TAO token deployed at:", address(taoToken));

        // Set TAO token address
        port.authorize("setTAOTokenAddress");
        port.setTAOTokenAddress(address(taoToken));
        console.log("TAO token address set in Port contract");

        // Step 3: Set fee values
        console.log("\n=== Step 3: Setting Fee Values ===");
        port.authorize("setCrossChainTaoFee");
        port.setCrossChainTaoFee(crossChainTaoFee);
        console.log("Cross-chain TAO fee set");

        port.authorize("setSubnetInferenceTaoFee");
        port.setSubnetInferenceTaoFee(subnetInferenceTaoFee);
        console.log("Subnet inference TAO fee set");

        port.authorize("setDefaultTaoFee");
        port.setDefaultTaoFee(defaultTaoFee);
        console.log("Default TAO fee set");

        // Step 4: Enable subnet 34 in supportedSubnets
        console.log("\n=== Step 4: Enabling Subnet 34 ===");
        uint256[] memory subnetIds = new uint256[](1);
        subnetIds[0] = 34;
        bool[] memory enabled = new bool[](1);
        enabled[0] = true;
        
        port.authorize("setSupportedSubnets");
        port.setSupportedSubnets(subnetIds, enabled);
        console.log("Subnet 34 enabled in supportedSubnets");

        // Step 5: Allow TAO token for subnet 34 (and optionally subnet 0, 1)
        console.log("\n=== Step 5: Allowing TAO Token for Subnets ===");
        uint256[] memory allowedSubnetIds = new uint256[](3);
        allowedSubnetIds[0] = 0;  // Cross-chain
        allowedSubnetIds[1] = 1;   // Subnet 1
        allowedSubnetIds[2] = 34;  // Subnet 34 (bitmind)
        
        address[] memory tokenAddresses = new address[](3);
        tokenAddresses[0] = address(taoToken);
        tokenAddresses[1] = address(taoToken);
        tokenAddresses[2] = address(taoToken);
        
        bool[] memory allowed = new bool[](3);
        allowed[0] = true;
        allowed[1] = true;
        allowed[2] = true;
        
        port.authorize("setAllowedSubnetTokens");
        port.setAllowedSubnetTokens(allowedSubnetIds, tokenAddresses, allowed);
        console.log("TAO token allowed for subnets: 0 (cross-chain), 1, and 34 (bitmind)");

        // Step 6: Optional - Deploy dummy ERC20 for subnet 34
        bool deployDummyToken = vm.envOr("DEPLOY_DUMMY_TOKEN_SUBNET34", false);
        if (deployDummyToken) {
            console.log("\n=== Step 6: Deploying Dummy ERC20 for Subnet 34 ===");
            MockERC20 dummyToken = new MockERC20("Subnet34Token", "S34");
            console.log("Dummy ERC20 token deployed at:", address(dummyToken));

            // Configure as subnet-specific token for subnet 34
            uint256[] memory subnetMappingIds = new uint256[](1);
            subnetMappingIds[0] = 34;
            address[] memory subnetTokenAddresses = new address[](1);
            subnetTokenAddresses[0] = address(dummyToken);

            port.authorize("setSubnetTokenMapping");
            port.setSubnetTokenMapping(subnetMappingIds, subnetTokenAddresses);
            console.log("Dummy token configured as subnet-specific token for subnet 34");

            // Set subnet token fee if provided
            uint256 subnetTokenFee = vm.envOr("SUBNET34_TOKEN_FEE", uint256(0));
            if (subnetTokenFee > 0) {
                uint256[] memory feeSubnetIds = new uint256[](1);
                feeSubnetIds[0] = 34;
                uint256[] memory fees = new uint256[](1);
                fees[0] = subnetTokenFee;

                port.authorize("setSubnetTokenFees");
                port.setSubnetTokenFees(feeSubnetIds, fees);
                console.log("Subnet 34 token fee set to:", subnetTokenFee);
            }
        } else {
            console.log("\n=== Step 6: Skipping Dummy Token Deployment ===");
            console.log("Set DEPLOY_DUMMY_TOKEN_SUBNET34=true to deploy dummy token");
        }

        console.log("\n=== Setup Complete ===");
        console.log("Port contract configured successfully!");
        console.log("TAO token address:", address(taoToken));
        console.log("Subnet 34 is now enabled and configured for bitmind");

        vm.stopBroadcast();
    }
}

