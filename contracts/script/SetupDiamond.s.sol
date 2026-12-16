// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Script.sol";
import "forge-std/console.sol";
import "../evm/facets/core/Diamond.sol";
import "../evm/interfaces/diamond/IDiamondLoupe.sol";

// Mock ERC20 for TAO token
contract MockERC20 {
    string public name;
    string public symbol;
    uint8 public decimals = 18;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    constructor(string memory _name, string memory _symbol) {
        name = _name;
        symbol = _symbol;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        emit Transfer(msg.sender, to, amount);
        return true;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(allowance[from][msg.sender] >= amount, "Insufficient allowance");
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        emit Transfer(from, to, amount);
        return true;
    }

    function mint(address to, uint256 amount) external {
        totalSupply += amount;
        balanceOf[to] += amount;
        emit Transfer(address(0), to, amount);
    }
}

/**
 * @title SetupDiamond
 * @notice Script to configure Diamond contract (similar to SetupPort but for Diamond)
 */
contract SetupDiamond is Script {
    // Interface for Diamond functions - we'll use low-level calls since Diamond uses fallback
    // For type safety, we can create interfaces, but for simplicity we'll use abi.encodeWithSelector
    
    function run() external {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        vm.startBroadcast(deployerPrivateKey);

        // Get Diamond address from environment (required)
        address diamondAddress = vm.envAddress("DIAMOND_ADDRESS");
        require(diamondAddress != address(0), "DIAMOND_ADDRESS must be set");
        
        console.log("=== Diamond Contract Setup ===");
        console.log("Diamond contract address:", diamondAddress);

        // Verify contract exists at address
        uint256 codeSize;
        assembly {
            codeSize := extcodesize(diamondAddress)
        }
        require(codeSize > 0, "No contract code found at DIAMOND_ADDRESS. Contract may not be deployed or anvil was restarted.");
        console.log("Contract code verified at address");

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
        setDistributionContract(diamondAddress, distributionContract);
        console.log("Distribution contract set to:", distributionContract);

        // Step 2: Deploy TAO token
        console.log("\n=== Step 2: Deploying TAO Token ===");
        MockERC20 taoToken = new MockERC20("TAO", "TAO");
        console.log("TAO token deployed at:", address(taoToken));

        // Set TAO token address
        setTAOTokenAddress(diamondAddress, address(taoToken));
        console.log("TAO token address set in Diamond contract");

        // Step 3: Set fee values
        console.log("\n=== Step 3: Setting Fee Values ===");
        setCrossChainTaoFee(diamondAddress, crossChainTaoFee);
        console.log("Cross-chain TAO fee set");

        setSubnetInferenceTaoFee(diamondAddress, subnetInferenceTaoFee);
        console.log("Subnet inference TAO fee set");

        setDefaultTaoFee(diamondAddress, defaultTaoFee);
        console.log("Default TAO fee set");

        // Step 4: Enable subnet 34 in supportedSubnets
        console.log("\n=== Step 4: Enabling Subnet 34 ===");
        uint256[] memory subnetIds = new uint256[](1);
        subnetIds[0] = 34;
        bool[] memory enabled = new bool[](1);
        enabled[0] = true;
        
        setSupportedSubnets(diamondAddress, subnetIds, enabled);
        console.log("Subnet 34 enabled");

        // Step 5: Allow TAO token for subnet 34
        console.log("\n=== Step 5: Allowing TAO Token for Subnet 34 ===");
        address[] memory tokenAddresses = new address[](1);
        tokenAddresses[0] = address(taoToken);
        bool[] memory allowed = new bool[](1);
        allowed[0] = true;
        
        setAllowedSubnetTokens(diamondAddress, subnetIds, tokenAddresses, allowed);
        console.log("TAO token allowed for subnet 34");

        // Step 6: Deploy dummy ERC20 for subnet 34 (optional)
        bool deployDummyToken = vm.envOr("DEPLOY_DUMMY_TOKEN_SUBNET34", false);
        if (deployDummyToken) {
            console.log("\n=== Step 6: Deploying Dummy ERC20 for Subnet 34 ===");
            MockERC20 dummyToken = new MockERC20("Subnet34Token", "S34");
            console.log("Dummy ERC20 token deployed at:", address(dummyToken));

            // Configure as subnet-specific token for subnet 34
            address[] memory subnetTokenAddresses = new address[](1);
            subnetTokenAddresses[0] = address(dummyToken);

            setSubnetTokenMapping(diamondAddress, subnetIds, subnetTokenAddresses);
            console.log("Dummy token configured as subnet-specific token for subnet 34");

            // Set subnet token fee if provided
            uint256 subnetTokenFee = vm.envOr("SUBNET34_TOKEN_FEE", uint256(0));
            if (subnetTokenFee > 0) {
                uint256[] memory fees = new uint256[](1);
                fees[0] = subnetTokenFee;

                setSubnetTokenFees(diamondAddress, subnetIds, fees);
                console.log("Subnet 34 token fee set to:", subnetTokenFee);
            }
        } else {
            console.log("\n=== Step 6: Skipping Dummy Token Deployment ===");
            console.log("Set DEPLOY_DUMMY_TOKEN_SUBNET34=true to deploy dummy token");
        }

        console.log("\n=== Setup Complete ===");
        console.log("Diamond contract configured successfully!");
        console.log("TAO token address:", address(taoToken));
        console.log("Subnet 34 is now enabled and configured for bitmind");

        vm.stopBroadcast();
    }

    // Helper functions to call Diamond functions via low-level calls
    function setDistributionContract(address diamond, address _contract) internal {
        bytes memory data = abi.encodeWithSelector(
            bytes4(keccak256("setDistributionContract(address)")),
            _contract
        );
        (bool success, ) = diamond.call(data);
        require(success, "Failed to set distribution contract");
    }

    function setTAOTokenAddress(address diamond, address _taoAddress) internal {
        bytes memory data = abi.encodeWithSelector(
            bytes4(keccak256("setTAOTokenAddress(address)")),
            _taoAddress
        );
        (bool success, ) = diamond.call(data);
        require(success, "Failed to set TAO token address");
    }

    function setCrossChainTaoFee(address diamond, uint256 _fee) internal {
        bytes memory data = abi.encodeWithSelector(
            bytes4(keccak256("setCrossChainTaoFee(uint256)")),
            _fee
        );
        (bool success, ) = diamond.call(data);
        require(success, "Failed to set cross-chain TAO fee");
    }

    function setSubnetInferenceTaoFee(address diamond, uint256 _fee) internal {
        bytes memory data = abi.encodeWithSelector(
            bytes4(keccak256("setSubnetInferenceTaoFee(uint256)")),
            _fee
        );
        (bool success, ) = diamond.call(data);
        require(success, "Failed to set subnet inference TAO fee");
    }

    function setDefaultTaoFee(address diamond, uint256 _fee) internal {
        bytes memory data = abi.encodeWithSelector(
            bytes4(keccak256("setDefaultTaoFee(uint256)")),
            _fee
        );
        (bool success, ) = diamond.call(data);
        require(success, "Failed to set default TAO fee");
    }

    function setSupportedSubnets(address diamond, uint256[] memory subnetIds, bool[] memory enabled) internal {
        bytes memory data = abi.encodeWithSelector(
            bytes4(keccak256("setSupportedSubnets(uint256[],bool[])")),
            subnetIds,
            enabled
        );
        (bool success, ) = diamond.call(data);
        require(success, "Failed to set supported subnets");
    }

    function setAllowedSubnetTokens(address diamond, uint256[] memory subnetIds, address[] memory tokenAddresses, bool[] memory allowed) internal {
        bytes memory data = abi.encodeWithSelector(
            bytes4(keccak256("setAllowedSubnetTokens(uint256[],address[],bool[])")),
            subnetIds,
            tokenAddresses,
            allowed
        );
        (bool success, ) = diamond.call(data);
        require(success, "Failed to set allowed subnet tokens");
    }

    function setSubnetTokenMapping(address diamond, uint256[] memory subnetIds, address[] memory tokenAddresses) internal {
        bytes memory data = abi.encodeWithSelector(
            bytes4(keccak256("setSubnetTokenMapping(uint256[],address[])")),
            subnetIds,
            tokenAddresses
        );
        (bool success, ) = diamond.call(data);
        require(success, "Failed to set subnet token mapping");
    }

    function setSubnetTokenFees(address diamond, uint256[] memory subnetIds, uint256[] memory fees) internal {
        bytes memory data = abi.encodeWithSelector(
            bytes4(keccak256("setSubnetTokenFees(uint256[],uint256[])")),
            subnetIds,
            fees
        );
        (bool success, ) = diamond.call(data);
        require(success, "Failed to set subnet token fees");
    }
}

