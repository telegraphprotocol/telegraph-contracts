// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "../evm/Port.sol";
import "../evm/Proxy.sol";
import "../evm/ProxyDataBuilder.sol";

contract ProxyIntegrationTest is Test {
    // Contracts
    ProxyDataBuilder public proxyDataBuilder;
    PortContract public implementation;
    PortContract public implementationV2;
    TelegraphUpgradeableProxy public proxy;
    PortContract public port;

    // Test accounts
    address public owner;
    address public user1;
    address public user2;
    address public newOwner;

    // Deployment parameters
    string constant START_CHAIN = "ETH";
    uint256 constant CHAIN_ID = 1;
    string constant TOKEN_NAME = "Telegraph";
    string constant TOKEN_SYMBOL = "MSG";
    address constant ENTRY_ADDRESS = address(0);
    uint256 constant ENTRY_FEE = 1 ether;

    function setUp() public {
        owner = address(this);
        user1 = address(0x1);
        user2 = address(0x2);
        newOwner = address(0x3);

        // Deploy ProxyDataBuilder
        proxyDataBuilder = new ProxyDataBuilder();

        // Deploy implementation
        implementation = new PortContract();

        // Deploy proxy with initialization
        bytes memory constructData = proxyDataBuilder.getConstructData();
        proxy = new TelegraphUpgradeableProxy(constructData, address(implementation));

        // Get PortContract instance via proxy
        port = PortContract(payable(address(proxy)));

        // Set up distribution contract for testing
        address distributionContract = address(0x100);
        vm.deal(distributionContract, 100 ether);
        
        // Authorize and set distribution contract
        port.authorize("setDistributionContract");
        port.setDistributionContract(distributionContract);
    }

    // ============ Helper Functions ============

    function createSignature(
        bytes32 hash,
        uint256 privateKey
    ) internal pure returns (uint8 v, bytes32 r, bytes32 s) {
        (v, r, s) = vm.sign(privateKey, hash);
    }

    // ============ Test Cases ============

    /// @notice Test: Proxy correctly delegates view function calls
    function testProxyDelegatesViewFunctions() public view {
        // Call view functions through proxy
        string memory name = port.name();
        string memory symbol = port.symbol();
        uint256 chainId = port.chainId();
        string memory startChain = port.startChain();

        // Verify values are correct
        assertEq(name, TOKEN_NAME, "Proxy should delegate name()");
        assertEq(symbol, TOKEN_SYMBOL, "Proxy should delegate symbol()");
        assertEq(chainId, CHAIN_ID, "Proxy should delegate chainId()");
        assertEq(startChain, START_CHAIN, "Proxy should delegate startChain()");
    }

    /// @notice Test: Proxy stores state in proxy storage, not implementation
    function testProxyStateStorage() public {
        // Set a value through proxy
        address distributionContract = address(0x200);
        port.authorize("setDistributionContract");
        port.setDistributionContract(distributionContract);

        // Verify value is stored in proxy
        assertEq(port.distributionContract(), distributionContract, "State should be stored in proxy");

        // Verify implementation doesn't have this state
        assertEq(implementation.distributionContract(), address(0), "Implementation should not have proxy state");
    }

    /// @notice Test: Proxy delegates state-changing functions
    function testProxyDelegatesStateChangingFunctions() public {
        // Set chain ID through proxy
        port.authorize("setChainId");
        uint256 newChainId = 137; // Polygon
        port.setChainId(newChainId);

        // Verify state changed in proxy
        assertEq(port.chainId(), newChainId, "Proxy should store new chainId");

        // Verify implementation state unchanged
        assertEq(implementation.chainId(), 0, "Implementation state should be unchanged");
    }

    /// @notice Test: Proxy preserves state across multiple calls
    function testProxyStatePersistence() public {
        // Make multiple state changes
        port.authorize("setChainId");
        port.setChainId(137);

        port.authorize("setChainType");
        port.setChainType("POLYGON", true);

        // Verify all state is preserved
        assertEq(port.chainId(), 137, "ChainId should be preserved");
        assertTrue(port.isMainnet("POLYGON"), "Chain type should be preserved");
    }

    /// @notice Test: Proxy correctly handles payable functions
    function testProxyHandlesPayableFunctions() public {
        // Add a signer (requires ETH payment)
        address signer = address(0x500);
        vm.deal(signer, 10 ether);
        
        // Set entry fee
        port.authorize("setEntryFees");
        address[] memory feeAddresses = new address[](1);
        feeAddresses[0] = ENTRY_ADDRESS;
        uint256[] memory fees = new uint256[](1);
        fees[0] = ENTRY_FEE;
        port.setEntryFees(feeAddresses, fees);

        // Add signer with ETH payment
        vm.prank(signer);
        port.addSigner{value: ENTRY_FEE}(
            signer,
            ENTRY_ADDRESS,
            "test.com",
            "Test Signer",
            new uint8[](0),
            new bytes32[](0),
            new bytes32[](0),
            new bytes32[](0)
        );

        // Verify signer was added
        address[] memory signers = port.getSigners();
        assertEq(signers.length, 1, "Signer should be added");
        assertEq(signers[0], signer, "Correct signer should be added");
    }

    /// @notice Test: Proxy delegates to correct implementation address
    function testProxyDelegatesToCorrectImplementation() public view {
        // Get implementation address from proxy storage
        // The implementation address is stored at keccak256("PROXIABLE")
        bytes32 slot = 0xc5f16f0fcc639fa48a6947836d9850f504798523bf8c9a3a87d5876cf622bcf7;
        address storedImpl = address(uint160(uint256(vm.load(address(proxy), slot))));
        
        assertEq(storedImpl, address(implementation), "Proxy should store correct implementation address");
    }

    /// @notice Test: Proxy upgrade mechanism
    function testProxyUpgrade() public {
        // Deploy new implementation
        implementationV2 = new PortContract();

        // Get current state before upgrade
        uint256 oldChainId = port.chainId();
        string memory oldStartChain = port.startChain();
        address[] memory oldOwners = port.getSuperAdmins();

        // Authorize upgrade
        port.authorize("updateCode");
        
        // Perform upgrade
        port.updateCode(address(implementationV2));

        // Verify state is preserved after upgrade
        assertEq(port.chainId(), oldChainId, "ChainId should be preserved after upgrade");
        assertEq(port.startChain(), oldStartChain, "StartChain should be preserved after upgrade");
        
        address[] memory newOwners = port.getSuperAdmins();
        assertEq(newOwners.length, oldOwners.length, "Owners should be preserved");
        assertEq(newOwners[0], oldOwners[0], "Owner address should be preserved");

        // Verify new implementation address is stored
        bytes32 slot = 0xc5f16f0fcc639fa48a6947836d9850f504798523bf8c9a3a87d5876cf622bcf7;
        address storedImpl = address(uint160(uint256(vm.load(address(proxy), slot))));
        assertEq(storedImpl, address(implementationV2), "Proxy should point to new implementation");
    }

    /// @notice Test: Proxy upgrade requires authorization
    function testProxyUpgradeRequiresAuthorization() public {
        // Deploy new implementation
        implementationV2 = new PortContract();

        // Try to upgrade without authorization - should fail
        vm.expectRevert("Function not authorized by enough owners");
        port.updateCode(address(implementationV2));
    }

    /// @notice Test: Proxy upgrade clears authorization after execution
    function testProxyUpgradeClearsAuthorization() public {
        // Deploy new implementation
        implementationV2 = new PortContract();

        // Authorize upgrade
        port.authorize("updateCode");
        
        // Perform upgrade
        port.updateCode(address(implementationV2));

        // Try to upgrade again without re-authorization - should fail
        implementationV2 = new PortContract();
        vm.expectRevert("Function not authorized by enough owners");
        port.updateCode(address(implementationV2));
    }

    /// @notice Test: Proxy correctly handles revert from implementation
    function testProxyHandlesImplementationRevert() public {
        // Try to call a function that will revert
        // Attempting to set chain ID without authorization should revert
        vm.expectRevert("Function not authorized by enough owners");
        port.setChainId(999);
    }

    /// @notice Test: Proxy preserves msg.sender correctly
    function testProxyPreservesMsgSender() public {
        // Call a function that checks msg.sender
        address[] memory owners = port.getSuperAdmins();
        assertEq(owners[0], owner, "Owner should be the original deployer (this contract)");

        // Call from different address
        vm.prank(user1);
        address[] memory ownersFromUser1 = port.getSuperAdmins();
        // The owner should still be the original deployer, not user1
        assertEq(ownersFromUser1[0], owner, "Owner should remain original deployer");
    }

    /// @notice Test: Proxy correctly handles events from implementation
    function testProxyEmitsEvents() public {
        // Add a signer which should emit NewSigner event
        address signer = address(0x600);
        vm.deal(signer, 10 ether);
        
        // Set entry fee
        port.authorize("setEntryFees");
        address[] memory feeAddresses = new address[](1);
        feeAddresses[0] = ENTRY_ADDRESS;
        uint256[] memory fees = new uint256[](1);
        fees[0] = ENTRY_FEE;
        port.setEntryFees(feeAddresses, fees);

        // Expect NewSigner event
        vm.expectEmit(true, false, false, true);
        emit PortContract.NewSigner(signer, "test.com");

        vm.prank(signer);
        port.addSigner{value: ENTRY_FEE}(
            signer,
            ENTRY_ADDRESS,
            "test.com",
            "Test Signer",
            new uint8[](0),
            new bytes32[](0),
            new bytes32[](0),
            new bytes32[](0)
        );
    }

    /// @notice Test: Proxy fallback function handles all calls
    function testProxyFallbackHandlesAllCalls() public {
        // Test that any function call goes through fallback
        // This is implicitly tested by all other tests, but let's be explicit
        
        // Call a function that doesn't exist - should revert
        (bool success, ) = address(proxy).call(
            abi.encodeWithSignature("nonExistentFunction()")
        );
        assertFalse(success, "Non-existent function should revert through fallback");
    }

    /// @notice Test: Proxy correctly handles receive() function
    function testProxyReceiveFunction() public {
        // Send ETH to proxy
        vm.deal(address(this), 1 ether);
        (bool success, ) = address(proxy).call{value: 1 ether}("");
        assertTrue(success, "Should be able to send ETH to proxy");
        
        // Verify proxy received ETH
        assertEq(address(proxy).balance, 1 ether, "Proxy should receive ETH");
    }

    /// @notice Test: Multiple proxies can use same implementation
    function testMultipleProxiesSameImplementation() public {
        // Deploy second proxy with same implementation
        bytes memory constructData = proxyDataBuilder.getConstructData();
        TelegraphUpgradeableProxy proxy2 = new TelegraphUpgradeableProxy(constructData, address(implementation));
        PortContract port2 = PortContract(payable(address(proxy2)));

        // Set different state in each proxy
        port.authorize("setChainId");
        port.setChainId(1);

        port2.authorize("setChainId");
        port2.setChainId(137);

        // Verify each proxy has its own state
        assertEq(port.chainId(), 1, "First proxy should have chainId 1");
        assertEq(port2.chainId(), 137, "Second proxy should have chainId 137");
    }

    /// @notice Test: Proxy upgrade to incompatible implementation fails
    function testProxyUpgradeIncompatibleImplementation() public {
        // Try to upgrade to a contract that doesn't implement proxiableUUID
        // Create a simple contract that doesn't have proxiableUUID
        IncompatibleContract incompatible = new IncompatibleContract();
        
        port.authorize("updateCode");
        
        // This should fail because the new contract doesn't have proxiableUUID
        // The updateCodeAddress function checks proxiableUUID, which will revert
        // when called on a contract that doesn't implement it
        vm.expectRevert();
        port.updateCode(address(incompatible));
    }

    /// @notice Test: Proxy state isolation from implementation
    function testProxyStateIsolation() public {
        // Make state changes through proxy
        port.authorize("setChainId");
        port.setChainId(100);

        // Directly call implementation (should fail - either library lock or auth check)
        // The implementation requires authorization, so it will fail with auth error
        vm.expectRevert();
        implementation.setChainId(200);

        // Verify proxy state unchanged
        assertEq(port.chainId(), 100, "Proxy state should be unchanged");
    }
}

// Helper contract for testing incompatible upgrade
contract IncompatibleContract {
    function someFunction() public pure returns (uint256) {
        return 123;
    }
}

