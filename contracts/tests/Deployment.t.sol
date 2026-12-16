// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "../evm/Port.sol";
import "../evm/Proxy.sol";
import "../evm/ProxyDataBuilder.sol";

contract DeploymentTest is Test {
    // Contracts
    ProxyDataBuilder public proxyDataBuilder;
    PortContract public portImplementation;
    TelegraphUpgradeableProxy public proxy;
    PortContract public port;

    // Test accounts
    address public owner;
    address public user1;
    address public user2;

    // Deployment parameters
    string constant START_CHAIN = "ETH";
    uint256 constant CHAIN_ID = 1;
    string constant TOKEN_NAME = "Telegraph";
    string constant TOKEN_SYMBOL = "MSG";
    address constant ENTRY_ADDRESS = address(0);
    uint256 constant ENTRY_FEE = 1 wei;

    function setUp() public {
        owner = address(this);
        user1 = address(0x1);
        user2 = address(0x2);
    }

    // ============ Helper Functions ============

    function deployProxyDataBuilder() internal returns (ProxyDataBuilder) {
        ProxyDataBuilder builder = new ProxyDataBuilder();
        return builder;
    }

    function deployPortImplementation() internal returns (PortContract) {
        PortContract impl = new PortContract();
        return impl;
    }

    function deployProxy(
        bytes memory constructData,
        address implementation
    ) internal returns (TelegraphUpgradeableProxy) {
        TelegraphUpgradeableProxy proxyInstance = new TelegraphUpgradeableProxy(
            constructData,
            implementation
        );
        return proxyInstance;
    }

    function initializePort(
        PortContract portInstance,
        string memory _startChain,
        uint256 _chainId,
        string memory _name,
        string memory _symbol,
        address entryAddress,
        uint256 entryFee
    ) internal {
        portInstance.proxyConstructor(
            _startChain,
            _chainId,
            _name,
            _symbol,
            entryAddress,
            entryFee
        );
    }

    function getFullDeployment()
        internal
        returns (
            ProxyDataBuilder,
            PortContract,
            TelegraphUpgradeableProxy,
            PortContract
        )
    {
        ProxyDataBuilder builder = deployProxyDataBuilder();
        PortContract impl = deployPortImplementation();
        bytes memory constructData = builder.getConstructData();
        TelegraphUpgradeableProxy proxyInstance = deployProxy(
            constructData,
            address(impl)
        );
        PortContract portInstance = PortContract(payable(address(proxyInstance)));
        // Note: proxy constructor already initializes the contract via delegatecall
        // No need to call initializePort() again
        return (builder, impl, proxyInstance, portInstance);
    }

    // ============ Test Cases ============

    /// @notice Test 1: Deploy ProxyDataBuilder
    function testDeployProxyDataBuilder() public {
        ProxyDataBuilder builder = deployProxyDataBuilder();

        // Verify deployment succeeds
        assertTrue(address(builder) != address(0), "ProxyDataBuilder address should not be zero");

        // Verify getConstructData() returns valid bytes
        bytes memory constructData = builder.getConstructData();
        assertTrue(constructData.length > 0, "Constructor data should not be empty");
    }

    /// @notice Test 2: Deploy PortContract Implementation
    function testDeployPortImplementation() public {
        PortContract impl = deployPortImplementation();

        // Verify deployment succeeds
        assertTrue(address(impl) != address(0), "PortContract address should not be zero");

        // Verify contract is not initialized (can't call proxyConstructor directly)
        // The contract should not have startChain set
        // We can't directly check initialized state, but we can verify
        // that calling proxyConstructor on implementation directly would fail
        // if it's already initialized through proxy
    }

    /// @notice Test 3: Deploy Proxy with Implementation
    function testDeployProxyWithImplementation() public {
        // Deploy ProxyDataBuilder
        ProxyDataBuilder builder = deployProxyDataBuilder();

        // Deploy PortContract implementation
        PortContract impl = deployPortImplementation();

        // Get constructor data from ProxyDataBuilder
        bytes memory constructData = builder.getConstructData();
        assertTrue(constructData.length > 0, "Constructor data should not be empty");

        // Deploy TelegraphUpgradeableProxy with constructor data and implementation address
        TelegraphUpgradeableProxy proxyInstance = deployProxy(
            constructData,
            address(impl)
        );

        // Verify proxy deployment succeeds
        assertTrue(
            address(proxyInstance) != address(0),
            "Proxy address should not be zero"
        );
        assertTrue(
            address(proxyInstance) != address(impl),
            "Proxy address should be different from implementation"
        );
    }

    /// @notice Test 4: Initialize PortContract via Proxy
    function testInitializePortContractViaProxy() public {
        // Complete deployment setup
        (, , , PortContract portInstance) = getFullDeployment();

        // Verify initialization succeeds by checking contract state
        assertEq(portInstance.startChain(), START_CHAIN, "startChain should be set");
        assertEq(portInstance.chainId(), CHAIN_ID, "chainId should be set");
        assertEq(portInstance.name(), TOKEN_NAME, "Token name should be set");
        assertEq(portInstance.symbol(), TOKEN_SYMBOL, "Token symbol should be set");
        assertEq(
            portInstance.entryFees(ENTRY_ADDRESS),
            ENTRY_FEE,
            "Entry fee should be set"
        );

        // Verify AuthLib is initialized (check that owner exists)
        address[] memory owners = portInstance.getSuperAdmins();
        assertEq(owners.length, 1, "Should have one initial owner");
        assertEq(owners[0], owner, "Owner should be the deployer");
    }

    /// @notice Test 5: Verify Proxy Delegation
    function testVerifyProxyDelegation() public {
        // Complete deployment and initialization
        (, , , PortContract portInstance) = getFullDeployment();

        // Call view functions via proxy
        string memory name = portInstance.name();
        string memory symbol = portInstance.symbol();
        uint256 chainId = portInstance.chainId();
        string memory startChain = portInstance.startChain();

        // Verify it returns correct values from implementation
        assertEq(name, TOKEN_NAME, "Proxy should delegate name() correctly");
        assertEq(symbol, TOKEN_SYMBOL, "Proxy should delegate symbol() correctly");
        assertEq(chainId, CHAIN_ID, "Proxy should delegate chainId() correctly");
        assertEq(startChain, START_CHAIN, "Proxy should delegate startChain() correctly");
    }

    /// @notice Test 6: Verify Contract State
    function testVerifyContractState() public {
        // Complete deployment and initialization
        (, , , PortContract portInstance) = getFullDeployment();

        // Verify ERC20 token name is "Telegraph"
        assertEq(portInstance.name(), TOKEN_NAME, "Token name should be 'Telegraph'");

        // Verify ERC20 token symbol is "MSG"
        assertEq(portInstance.symbol(), TOKEN_SYMBOL, "Token symbol should be 'MSG'");

        // Verify startChain is "ETH"
        assertEq(portInstance.startChain(), START_CHAIN, "startChain should be 'ETH'");

        // Verify chainId is 1
        assertEq(portInstance.chainId(), CHAIN_ID, "chainId should be 1");

        // Verify entryFees[address(0)] is set
        assertEq(
            portInstance.entryFees(ENTRY_ADDRESS),
            ENTRY_FEE,
            "Entry fee for address(0) should be set"
        );

        // Verify initial owner is set in AuthLib
        address[] memory owners = portInstance.getSuperAdmins();
        assertEq(owners.length, 1, "Should have one initial owner");
        assertEq(owners[0], owner, "Initial owner should be the deployer");

        // Verify no signers initially
        address[] memory signers = portInstance.getSigners();
        assertEq(signers.length, 0, "Should have no signers initially");
    }

    /// @notice Test: Full deployment flow in one test
    function testFullDeploymentFlow() public {
        // Step 1: Deploy ProxyDataBuilder
        ProxyDataBuilder builder = deployProxyDataBuilder();
        assertTrue(address(builder) != address(0), "ProxyDataBuilder should deploy");

        // Step 2: Deploy PortContract implementation
        PortContract impl = deployPortImplementation();
        assertTrue(address(impl) != address(0), "PortContract should deploy");

        // Step 3: Get constructor data
        bytes memory constructData = builder.getConstructData();
        assertTrue(constructData.length > 0, "Constructor data should exist");

        // Step 4: Deploy proxy (this also initializes via constructor)
        TelegraphUpgradeableProxy proxyInstance = deployProxy(
            constructData,
            address(impl)
        );
        assertTrue(address(proxyInstance) != address(0), "Proxy should deploy");

        // Step 5: Get PortContract instance via proxy
        PortContract portInstance = PortContract(payable(address(proxyInstance)));

        // Step 6: Verify everything is initialized (proxy constructor already initialized)
        assertEq(portInstance.name(), TOKEN_NAME, "Name should be set");
        assertEq(portInstance.symbol(), TOKEN_SYMBOL, "Symbol should be set");
        assertEq(portInstance.chainId(), CHAIN_ID, "ChainId should be set");
        assertEq(portInstance.startChain(), START_CHAIN, "StartChain should be set");
    }

    /// @notice Test: Verify proxy cannot be initialized twice
    function testProxyCannotBeInitializedTwice() public {
        (, , , PortContract portInstance) = getFullDeployment();

        // Try to initialize again - should fail
        vm.expectRevert("Contract is already initialized");
        initializePort(
            portInstance,
            START_CHAIN,
            CHAIN_ID,
            TOKEN_NAME,
            TOKEN_SYMBOL,
            ENTRY_ADDRESS,
            ENTRY_FEE
        );
    }

    /// @notice Test: Verify entry address must be zero address
    function testEntryAddressMustBeZero() public {
        PortContract impl = deployPortImplementation();
        
        // Create constructor data with non-zero entry address - should fail during proxy deployment
        bytes memory constructData = abi.encodeWithSelector(
            bytes4(keccak256("proxyConstructor(string,uint256,string,string,address,uint256)")),
            START_CHAIN,
            CHAIN_ID,
            TOKEN_NAME,
            TOKEN_SYMBOL,
            address(0x123), // Non-zero address - should cause revert
            ENTRY_FEE
        );

        // Deploying proxy with invalid constructor data should fail
        // The proxy constructor will catch the revert and return "Construction failed"
        vm.expectRevert("Construction failed");
        new TelegraphUpgradeableProxy(constructData, address(impl));
    }

    /// @notice Test: Verify proxy constructor data format
    function testProxyConstructorDataFormat() public {
        ProxyDataBuilder builder = deployProxyDataBuilder();
        bytes memory constructData = builder.getConstructData();

        // Verify constructor data is not empty
        assertTrue(constructData.length > 0, "Constructor data should not be empty");

        // The data should start with the function selector
        // proxyConstructor(string,uint256,string,string,address,uint256)
        bytes4 expectedSelector = bytes4(
            keccak256("proxyConstructor(string,uint256,string,string,address,uint256)")
        );
        bytes4 actualSelector = bytes4(constructData);
        assertEq(
            actualSelector,
            expectedSelector,
            "Constructor data should start with correct function selector"
        );
    }
}

