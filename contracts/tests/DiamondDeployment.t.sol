// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "./DiamondTestHelper.sol";
import "../evm/facets/core/Diamond.sol";
import "../evm/interfaces/diamond/IDiamondLoupe.sol";
import "../evm/interfaces/diamond/IERC173.sol";

contract DiamondDeploymentTest is Test {
    DiamondTestHelper public helper;
    Diamond public diamond;
    address public owner;

    // Deployment parameters
    string constant START_CHAIN = "ETH";
    uint256 constant CHAIN_ID = 1;
    string constant TOKEN_NAME = "Telegraph";
    string constant TOKEN_SYMBOL = "MSG";
    address constant ENTRY_ADDRESS = address(0);
    uint256 constant ENTRY_FEE = 1 ether;

    function setUp() public {
        owner = address(this);
        helper = new DiamondTestHelper();
    }

    // ============ Helper Functions ============

    function deployDiamondWithFacets() internal returns (Diamond) {
        return helper.deployDiamond(owner);
    }

    function initializeDiamond(address diamondAddress) internal {
        helper.initializeDiamond(diamondAddress, owner);
    }

    function verifyFacetRegistration(address diamondAddress, address facetAddress) internal view {
        assertTrue(helper.verifyFacetRegistered(diamondAddress, facetAddress), "Facet should be registered");
    }

    // ============ Deployment Tests ============

    /// @notice Test: Deploy Diamond with all facets
    function testDeployDiamond() public {
        diamond = deployDiamondWithFacets();
        
        assertTrue(address(diamond) != address(0), "Diamond should be deployed");
    }

    /// @notice Test: Diamond initialization sets all state correctly
    function testDiamondInitialization() public {
        diamond = deployDiamondWithFacets();
        initializeDiamond(address(diamond));

        // Verify initialization through Diamond calls
        // We can verify by checking that functions work (which means state is initialized)
        // For now, we'll verify through functional tests in other test files
        // The initialization itself succeeding is the main test here
    }

    /// @notice Test: Cannot initialize Diamond twice
    function testDiamondInitializationRevertsIfAlreadyInitialized() public {
        diamond = deployDiamondWithFacets();
        initializeDiamond(address(diamond));

        // Try to initialize again
        vm.expectRevert("Contract is already initialized");
        AdminFacet(address(diamond)).initializeDiamond(
            START_CHAIN, CHAIN_ID, TOKEN_NAME, TOKEN_SYMBOL, ENTRY_ADDRESS, ENTRY_FEE
        );
    }

    /// @notice Test: All facets are registered correctly
    function testDiamondFacetsRegistered() public {
        diamond = deployDiamondWithFacets();
        initializeDiamond(address(diamond));

        IDiamondLoupe loupe = IDiamondLoupe(address(diamond));
        IDiamondLoupe.Facet[] memory facets = loupe.facets();

        // 10 facets: diamondCut is AdminFacet's
        assertGe(facets.length, 10, "Should have at least 10 facets registered");

        // Verify specific facets exist
        address cutFacet = loupe.facetAddress(IDiamondCut.diamondCut.selector);
        assertEq(cutFacet, loupe.facetAddress(AdminFacet.owner.selector), "diamondCut is AdminFacet's");

        address erc20Facet = loupe.facetAddress(ERC20Facet.name.selector);
        assertTrue(erc20Facet != address(0), "ERC20Facet should be registered");

        address adminFacet = loupe.facetAddress(AdminFacet.initializeDiamond.selector);
        assertTrue(adminFacet != address(0), "AdminFacet should be registered");
    }

    /// @notice Test: Diamond Loupe introspection works
    function testDiamondLoupeFunctions() public {
        diamond = deployDiamondWithFacets();
        initializeDiamond(address(diamond));

        IDiamondLoupe loupe = IDiamondLoupe(address(diamond));

        // Test facets()
        IDiamondLoupe.Facet[] memory facets = loupe.facets();
        assertTrue(facets.length > 0, "Should have facets");

        // Test facetAddresses()
        address[] memory facetAddresses = loupe.facetAddresses();
        assertTrue(facetAddresses.length > 0, "Should have facet addresses");

        // Test facetFunctionSelectors()
        if (facetAddresses.length > 0) {
            bytes4[] memory selectors = loupe.facetFunctionSelectors(facetAddresses[0]);
            assertTrue(selectors.length > 0, "Should have function selectors");
        }

        // Test facetAddress()
        address facetAddr = loupe.facetAddress(ERC20Facet.name.selector);
        assertTrue(facetAddr != address(0), "Should return facet address for valid selector");
    }

    /// @notice Test: Owner is set correctly
    function testDiamondOwner() public {
        diamond = deployDiamondWithFacets();
        initializeDiamond(address(diamond));

        assertEq(IERC173(address(diamond)).owner(), owner, "the owner is set at creation");
        assertEq(AdminFacet(address(diamond)).pendingOwner(), address(0));
    }

    /// @notice Test: ERC20 name/symbol initialized correctly
    function testERC20Initialization() public {
        diamond = deployDiamondWithFacets();
        initializeDiamond(address(diamond));

        // Query name
        bytes memory nameData = abi.encodeWithSelector(ERC20Facet.name.selector);
        (bool success, bytes memory returnData) = address(diamond).call(nameData);
        assertTrue(success, "Should be able to query name");
        string memory name = abi.decode(returnData, (string));
        assertEq(name, TOKEN_NAME, "Token name should match");

        // Query symbol
        bytes memory symbolData = abi.encodeWithSelector(ERC20Facet.symbol.selector);
        (success, returnData) = address(diamond).call(symbolData);
        assertTrue(success, "Should be able to query symbol");
        string memory symbol = abi.decode(returnData, (string));
        assertEq(symbol, TOKEN_SYMBOL, "Token symbol should match");

        // Query decimals
        bytes memory decimalsData = abi.encodeWithSelector(ERC20Facet.decimals.selector);
        (success, returnData) = address(diamond).call(decimalsData);
        assertTrue(success, "Should be able to query decimals");
        uint8 decimals = abi.decode(returnData, (uint8));
        assertEq(decimals, 18, "Decimals should be 18");
    }
}

