// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "./DiamondTestHelper.sol";
import "../evm/facets/core/Diamond.sol";
import "../evm/facets/ERC20Facet.sol";
import "../evm/facets/AdminFacet.sol";
import "../evm/facets/CrossChainFacet.sol";
import "../evm/facets/GasFacet.sol";
import "../evm/facets/SignerFacet.sol";
import "../evm/facets/RewardFacet.sol";
import "../evm/facets/ViewFacet.sol";
import "../evm/interfaces/OnChainData.sol";

contract DiamondFacetTests is Test {
    DiamondTestHelper public helper;
    Diamond public diamond;
    address public owner;
    address public user1;
    address public user2;
    address public distributionContract;

    function setUp() public {
        owner = address(this);
        user1 = address(0x1);
        user2 = address(0x2);
        distributionContract = address(0x1000);

        helper = new DiamondTestHelper();
        diamond = helper.deployDiamond(owner);
        helper.initializeDiamond(address(diamond), owner);

        bytes memory setDistData = abi.encodeWithSelector(
            bytes4(keccak256("setDistributionContract(address)")),
            distributionContract
        );
        (bool success1, ) = address(diamond).call(setDistData);
        require(success1, "Set distribution contract failed");
    }

    function callDiamond(bytes4 selector, bytes memory data) internal returns (bool success, bytes memory returnData) {
        bytes memory fullData = abi.encodePacked(selector, data);
        (success, returnData) = address(diamond).call(fullData);
    }

    function testERC20Name() public {
        bytes memory data = abi.encodeWithSelector(ERC20Facet.name.selector);
        (bool success, bytes memory returnData) = address(diamond).call(data);
        assertTrue(success, "Should be able to query name");
        string memory name = abi.decode(returnData, (string));
        assertEq(name, "Telegraph", "Token name should match");
    }

    function testERC20Symbol() public {
        bytes memory data = abi.encodeWithSelector(ERC20Facet.symbol.selector);
        (bool success, bytes memory returnData) = address(diamond).call(data);
        assertTrue(success, "Should be able to query symbol");
        string memory symbol = abi.decode(returnData, (string));
        assertEq(symbol, "MSG", "Token symbol should match");
    }

    function testERC20Decimals() public {
        bytes memory data = abi.encodeWithSelector(ERC20Facet.decimals.selector);
        (bool success, bytes memory returnData) = address(diamond).call(data);
        assertTrue(success, "Should be able to query decimals");
        uint8 decimals = abi.decode(returnData, (uint8));
        assertEq(decimals, 18, "Decimals should be 18");
    }

    function testERC20TotalSupply() public {
        bytes memory data = abi.encodeWithSelector(ERC20Facet.totalSupply.selector);
        (bool success, bytes memory returnData) = address(diamond).call(data);
        assertTrue(success, "Should be able to query totalSupply");
        uint256 supply = abi.decode(returnData, (uint256));
        assertEq(supply, 0, "Initial total supply should be 0");
    }

    function testERC20BalanceOf() public {
        bytes memory data = abi.encodeWithSelector(ERC20Facet.balanceOf.selector, user1);
        (bool success, bytes memory returnData) = address(diamond).call(data);
        assertTrue(success, "Should be able to query balanceOf");
        uint256 balance = abi.decode(returnData, (uint256));
        assertEq(balance, 0, "Initial balance should be 0");
    }

    function testSetDistributionContract() public {
        address newDistContract = address(0x2000);
        bytes memory setData = abi.encodeWithSelector(
            bytes4(keccak256("setDistributionContract(address)")),
            newDistContract
        );
        (bool success, ) = address(diamond).call(setData);
        assertTrue(success, "Distribution contract set successfully");
    }

    function testOwner() public view {
        assertEq(AdminFacet(address(diamond)).owner(), owner, "the deployer's owner");
    }

    function testDepositGas() public payable {
        uint256 amount = 1 ether;
        bytes memory data = abi.encodeWithSelector(GasFacet.depositGas.selector, amount);
        (bool success1, ) = address(diamond).call{value: amount}(data);
        assertTrue(success1, "Should be able to deposit gas");

        bytes memory balanceData = abi.encodeWithSelector(GasFacet.getUserGasBalance.selector, address(this));
        (bool success2, bytes memory returnData) = address(diamond).call(balanceData);
        assertTrue(success2, "Should be able to query gas balance");
        uint256 balance = abi.decode(returnData, (uint256));
        assertEq(balance, amount, "Gas balance should match deposit");
    }

    function testGetUserGasBalance() public payable {
        uint256 amount = 1 ether;
        bytes memory depositData = abi.encodeWithSelector(GasFacet.depositGas.selector, amount);
        (bool success1, ) = address(diamond).call{value: amount}(depositData);
        require(success1, "Deposit failed");

        bytes memory balanceData = abi.encodeWithSelector(GasFacet.getUserGasBalance.selector, address(this));
        (bool success2, bytes memory returnData) = address(diamond).call(balanceData);
        assertTrue(success2, "Should be able to query gas balance");
        uint256 balance = abi.decode(returnData, (uint256));
        assertEq(balance, amount, "Gas balance should match");
    }

    function testGetOutboundTransaction() public {
        bytes memory data = abi.encodeWithSelector(ViewFacet.getOutboundTransaction.selector, 0);
        (bool success, ) = address(diamond).call(data);
        assertTrue(success, "Should be able to query outbound transaction");
    }

    function testGetInboundTransaction() public {
        bytes memory data = abi.encodeWithSelector(ViewFacet.getInboundTransaction.selector, 0);
        (bool success, ) = address(diamond).call(data);
        assertTrue(success, "Should be able to query inbound transaction");
    }

    function testGetSubnetRequest() public {
        bytes memory data = abi.encodeWithSelector(ViewFacet.getSubnetRequest.selector, 0);
        (bool success, ) = address(diamond).call(data);
        assertTrue(success, "Should be able to query subnet request");
    }

    function testDetermineFeeInCoin() public {
        bytes memory data = abi.encodeWithSelector(ViewFacet.determineFeeInCoin.selector, "BSC");
        (bool success, ) = address(diamond).call(data);
        assertTrue(success, "Should be able to query fee");
    }
}