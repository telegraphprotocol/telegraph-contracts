// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "./DiamondTestHelper.sol";
import "../evm/facets/core/Diamond.sol";
import "../evm/facets/RewardFacet.sol";
import "../evm/interfaces/OnChainData.sol";

// Reuse DiamondMockERC20 from DiamondFacetTests.t.sol
// Note: In a real scenario, we'd extract this to a shared file
// For now, we'll define it here to avoid import conflicts
contract DiamondMockERC20ForIntegration {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public totalSupply;
    string public name;
    string public symbol;
    uint8 public decimals = 18;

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

// Mock contracts for Diamond tests (renamed to avoid conflicts)
interface IDiamondDestinationContract {
    function portMessage(
        address sender,
        OnChainData memory data,
        string memory _startChain
    ) external;
}

interface IDiamondSubnetReceiverContract {
    function subnetMessage(
        uint256 id,
        bool success,
        OnChainData calldata response,
        string calldata errorMessage
    ) external;
}

contract DiamondMockDestinationContract is IDiamondDestinationContract {
    address public lastSender;
    OnChainData internal lastData;
    string public lastStartChain;
    bool public messageReceived;
    
    function getLastData() external view returns (OnChainData memory) {
        return lastData;
    }

    function portMessage(
        address sender,
        OnChainData memory data,
        string memory _startChain
    ) external override {
        lastSender = sender;
        lastData = data;
        lastStartChain = _startChain;
        messageReceived = true;
    }
}

contract DiamondMockSubnetReceiverContract is IDiamondSubnetReceiverContract {
    uint256 public lastId;
    bool public lastSuccess;
    OnChainData internal lastResponse;
    string public lastErrorMessage;
    bool public messageReceived;
    
    function getLastResponse() external view returns (OnChainData memory) {
        return lastResponse;
    }

    function subnetMessage(
        uint256 id,
        bool success,
        OnChainData calldata response,
        string calldata errorMessage
    ) external override {
        lastId = id;
        lastSuccess = success;
        lastResponse = response;
        lastErrorMessage = errorMessage;
        messageReceived = true;
    }
}

/**
 * @title DiamondIntegrationTest
 * @notice Full integration tests for Diamond implementation
 * @dev Tests complete workflows similar to PortContractIntegration.t.sol
 */
contract DiamondIntegrationTest is Test {
    DiamondTestHelper public helper;
    Diamond public diamond;
    address public owner;
    address public owner2;
    address public user1;
    address public user2;
    address public signer1;
    address public signer2;
    address public distributionContract;
    DiamondMockERC20ForIntegration public mockToken;
    DiamondMockDestinationContract public mockDestination;
    DiamondMockSubnetReceiverContract public mockSubnetReceiver;

    // Private keys for signing
    uint256 privateKey1 = 0x1;
    uint256 privateKey2 = 0x2;

    function setUp() public {
        owner = address(this);
        owner2 = address(0x10);
        user1 = address(0x1);
        user2 = address(0x2);
        signer1 = address(0x100);
        signer2 = address(0x200);
        distributionContract = address(0x1000);

        helper = new DiamondTestHelper();
        diamond = helper.deployDiamond(owner);
        helper.initializeDiamond(address(diamond), owner);

        // Deploy mock contracts
        mockToken = new DiamondMockERC20ForIntegration("TestToken", "TEST");
        mockDestination = new DiamondMockDestinationContract();
        mockSubnetReceiver = new DiamondMockSubnetReceiverContract();

        // Fund accounts
        vm.deal(distributionContract, 100 ether);
        vm.deal(signer1, 10 ether);
        vm.deal(signer2, 10 ether);
        vm.deal(user1, 10 ether);
        vm.deal(user2, 10 ether);

        // Fund users with tokens
        mockToken.mint(user1, 1000 ether);
        mockToken.mint(user2, 1000 ether);

        // Set up distribution contract
        callDiamondFunction("setDistributionContract(address)", abi.encode(distributionContract));
    }

    // ============ Helper Functions ============

    function callDiamondFunction(string memory signature, bytes memory data) internal {
        bytes memory fullData = abi.encodePacked(bytes4(keccak256(bytes(signature))), data);
        (bool success, ) = address(diamond).call(fullData);
        require(success, "Function call failed");
    }

    function createOnChainData(
        address[] memory addresses,
        uint256[] memory integers,
        string[] memory strings,
        bool[] memory bools
    ) internal pure returns (OnChainData memory) {
        return OnChainData({
            addresses: addresses,
            integers: integers,
            strings: strings,
            bools: bools
        });
    }

    function createSignature(
        bytes32 hash,
        uint256 privateKey
    ) internal pure returns (uint8 v, bytes32 r, bytes32 s) {
        (v, r, s) = vm.sign(privateKey, hash);
    }

    function addSignerViaAdmin(address signer, string memory domain, string memory moniker) internal {
        bytes memory signerData = abi.encodeWithSelector(
            bytes4(keccak256("superAdminAddSigner(address,string,string)")),
            signer,
            domain,
            moniker
        );
        (bool success, ) = address(diamond).call(signerData);
        require(success, "Add signer failed");
    }
    
    /// @notice Setup mock signature for inbound message execution
    /// @dev Creates a valid signature hash that matches outbound message format
    function setupMockSignatureForInboundMessage(
        address sender,
        address destination,
        OnChainData memory data,
        string memory endChain,
        uint256 privateKey
    ) internal returns (uint8[] memory sigV, bytes32[] memory sigR, bytes32[] memory sigS, bytes32[] memory hashes) {
        // Get outboundIndex from Diamond
        bytes memory outboundIndexData = abi.encodeWithSelector(
            bytes4(keccak256("outboundIndex()"))
        );
        (bool success, bytes memory returnData) = address(diamond).call(outboundIndexData);
        require(success, "Failed to get outboundIndex");
        uint256 outboundIdx = abi.decode(returnData, (uint256));
        
        // Get chainId from Diamond
        bytes memory chainIdData = abi.encodeWithSelector(
            bytes4(keccak256("chainId()"))
        );
        (success, returnData) = address(diamond).call(chainIdData);
        require(success, "Failed to get chainId");
        uint256 chainIdValue = abi.decode(returnData, (uint256));
        
        // Generate hash that represents an outbound message
        // The hash should match what nodes would sign in production
        // Format: keccak256(outboundIndex, sender, destination, data, endChain)
        bytes32 messageHash = keccak256(abi.encodePacked(
            outboundIdx,
            sender,
            destination,
            abi.encode(data),
            endChain
        ));
        
        // Sign the message hash
        (uint8 v, bytes32 r, bytes32 s) = createSignature(messageHash, privateKey);
        
        // Return arrays
        sigV = new uint8[](1);
        sigV[0] = v;
        sigR = new bytes32[](1);
        sigR[0] = r;
        sigS = new bytes32[](1);
        sigS[0] = s;
        hashes = new bytes32[](1);
        hashes[0] = messageHash;
    }
    
    /// @notice Setup signers with timing that meets threshold requirements
    /// @dev Ensures signerTimeSum >= (block.timestamp - nodeStartTime) / 2
    function setupSignersForThreshold(address signer1Addr, address signer2Addr) internal {
        // Add first signer (this sets nodeStartTime)
        addSignerViaAdmin(signer1Addr, "signer1.com", "Signer 1");
        
        // Advance time to ensure threshold can be met
        // Threshold calculation: signerTimeSum >= (block.timestamp - nodeStartTime) / 2
        // If we have 2 signers, each with time difference, we need:
        // (time1 + time2) >= (currentTime - nodeStartTime) / 2
        // Advance time by a reasonable amount to make threshold easier to meet
        vm.warp(block.timestamp + 1 days);
        
        // Add second signer after time advancement (use signer2Addr if provided, otherwise use vm.addr(privateKey2))
        address signer2ToAdd = signer2Addr != address(0) ? signer2Addr : vm.addr(privateKey2);
        addSignerViaAdmin(signer2ToAdd, "signer2.com", "Signer 2");
        
        // Additional time advancement to ensure signer times accumulate
        vm.warp(block.timestamp + 1 days);
    }

    // Helper function to call Diamond view functions and get return value
    function callDiamondView(string memory signature) internal view returns (bytes memory) {
        bytes memory fullData = abi.encodePacked(bytes4(keccak256(bytes(signature))));
        bool success;
        bytes memory returnData;
        (success, returnData) = address(diamond).staticcall(fullData);
        require(success, "View function call failed");
        return returnData;
    }

    // ============ Integration Tests ============
}