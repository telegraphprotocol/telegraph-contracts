// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Script.sol";
import "forge-std/console.sol";
import "../evm/Port.sol";
import "../evm/Proxy.sol";

// Simple mock ERC20 for testing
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

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
        emit Transfer(address(0), to, amount);
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        emit Transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        emit Transfer(from, to, amount);
        return true;
    }
}

// Mock callback contract
contract MockSubnetReceiver {
    function subnetMessage(
        uint256,
        bool,
        OnChainData memory,
        string memory
    ) external {}
}

contract SetupLocalTestnet is Script {
    function run() external {
        uint256 deployerPrivateKey = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;
        address deployer = vm.addr(deployerPrivateKey);
        
        vm.startBroadcast(deployerPrivateKey);

        // 1. Deploy Mock TAO Token
        MockERC20 taoToken = new MockERC20("TAO", "TAO");
        console.log("TAO Token deployed at:", address(taoToken));
        
        // 2. Deploy Mock Distribution Contract
        address distributionContract = address(0x1000);
        vm.deal(distributionContract, 100 ether);
        console.log("Distribution contract:", distributionContract);
        
        // 3. Deploy Mock Callback Contract
        MockSubnetReceiver callbackContract = new MockSubnetReceiver();
        console.log("Callback contract deployed at:", address(callbackContract));
        
        // 4. Deploy Port Contract
        PortContract implementation = new PortContract();
        bytes memory constructData = abi.encodeWithSelector(
            bytes4(keccak256("proxyConstructor(string,uint256,string,string,address,uint256)")),
            "Local-Testnet",
            31337,
            "Telegraph",
            "MSG",
            address(0),
            1 ether
        );
        TelegraphUpgradeableProxy proxy = new TelegraphUpgradeableProxy(
            constructData,
            address(implementation)
        );
        PortContract port = PortContract(payable(address(proxy)));
        console.log("Port Contract deployed at:", address(port));
        
        // 5. Setup Port Contract
        port.authorize("setDistributionContract");
        port.setDistributionContract(distributionContract);
        
        port.authorize("setTAOTokenAddress");
        port.setTAOTokenAddress(address(taoToken));
        
        port.authorize("setDefaultTaoFee");
        port.setDefaultTaoFee(0.05 ether);
        
        port.authorize("setSubnetInferenceTaoFee");
        port.setSubnetInferenceTaoFee(0.05 ether);
        
        // Allow TAO for all test subnets: 1, 18 (Zeus), 32 (ItsAI), 34 (Bitmind), 64 (Chutes)
        port.authorize("setAllowedSubnetTokens");
        uint256[] memory subnetIds = new uint256[](5);
        subnetIds[0] = 1;
        subnetIds[1] = 18;
        subnetIds[2] = 32;
        subnetIds[3] = 34;
        subnetIds[4] = 64;
        address[] memory tokenAddresses = new address[](5);
        tokenAddresses[0] = address(taoToken);
        tokenAddresses[1] = address(taoToken);
        tokenAddresses[2] = address(taoToken);
        tokenAddresses[3] = address(taoToken);
        tokenAddresses[4] = address(taoToken);
        bool[] memory allowed = new bool[](5);
        allowed[0] = true;
        allowed[1] = true;
        allowed[2] = true;
        allowed[3] = true;
        allowed[4] = true;
        port.setAllowedSubnetTokens(subnetIds, tokenAddresses, allowed);
        
        // 6. Fund deployer with TAO tokens
        taoToken.mint(deployer, 1000 ether);
        console.log("Minted 1000 TAO to deployer");
        
        // 7. Approve TAO tokens for all test subnets
        taoToken.approve(address(port), type(uint256).max);
        port.setERC20Allowance(address(taoToken), 1000 ether, 1);
        port.setERC20Allowance(address(taoToken), 1000 ether, 18);
        port.setERC20Allowance(address(taoToken), 1000 ether, 32);
        port.setERC20Allowance(address(taoToken), 1000 ether, 34);
        port.setERC20Allowance(address(taoToken), 1000 ether, 64);
        console.log("Approved TAO tokens for subnets 1, 18, 32, 34, 64");
        
        console.log("========================================");
        console.log("Setup Complete!");
        console.log("========================================");
        console.log("EXPORT_PORT_ADDRESS=", address(port));
        console.log("EXPORT_TAO_TOKEN=", address(taoToken));
        console.log("EXPORT_CALLBACK_CONTRACT=", address(callbackContract));
        console.log("EXPORT_DISTRIBUTION_CONTRACT=", distributionContract);
        console.log("========================================");
        console.log("Port Contract deployed at:", address(port));
        console.log("TAO Token deployed at:", address(taoToken));
        console.log("Callback Contract deployed at:", address(callbackContract));
        console.log("Distribution Contract:", distributionContract);
        console.log("========================================");
        
        vm.stopBroadcast();
    }
}

