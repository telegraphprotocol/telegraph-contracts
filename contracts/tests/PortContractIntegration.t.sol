// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "../evm/Port.sol";
import "../evm/Proxy.sol";
import "../evm/ProxyDataBuilder.sol";

// OnChainData struct is imported from Port.sol (top-level struct)

// Interface for destination contract (matches PortContract.DestinationContract)
interface IDestinationContract {
    function portMessage(
        address sender,
        OnChainData memory data,
        string memory _startChain
    ) external;
}

// Interface for subnet receiver contract (matches PortContract.SubnetReceiverContract)
interface ISubnetReceiverContract {
    function subnetMessage(
        uint256 id,
        bool success,
        OnChainData calldata response,
        string calldata errorMessage
    ) external;
}

// Mock destination contract for testing inbound messages
contract MockDestinationContract is IDestinationContract {
    address public lastSender;
    address[] public lastAddresses;
    uint256[] public lastIntegers;
    string[] public lastStrings;
    bool[] public lastBools;
    string public lastStartChain;
    bool public messageReceived;

    function portMessage(
        address sender,
        OnChainData memory data,
        string memory _startChain
    ) external override {
        lastSender = sender;
        lastAddresses = data.addresses;
        lastIntegers = data.integers;
        lastStrings = data.strings;
        lastBools = data.bools;
        lastStartChain = _startChain;
        messageReceived = true;
    }
}

// Mock ERC20 token for testing fees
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

// Mock subnet receiver contract
contract MockSubnetReceiverContract is ISubnetReceiverContract {
    uint256 public lastId;
    bool public lastSuccess;
    address[] public lastAddresses;
    uint256[] public lastIntegers;
    string[] public lastStrings;
    bool[] public lastBools;
    string public lastErrorMessage;
    bool public messageReceived;

    function subnetMessage(
        uint256 id,
        bool success,
        OnChainData calldata response,
        string calldata errorMessage
    ) external override {
        lastId = id;
        lastSuccess = success;
        // Copy calldata arrays to storage
        for (uint i = 0; i < response.addresses.length; i++) {
            lastAddresses.push(response.addresses[i]);
        }
        for (uint i = 0; i < response.integers.length; i++) {
            lastIntegers.push(response.integers[i]);
        }
        for (uint i = 0; i < response.strings.length; i++) {
            lastStrings.push(response.strings[i]);
        }
        for (uint i = 0; i < response.bools.length; i++) {
            lastBools.push(response.bools[i]);
        }
        lastErrorMessage = errorMessage;
        messageReceived = true;
    }
}

contract PortContractIntegrationTest is Test {
    // Contracts
    ProxyDataBuilder public proxyDataBuilder;
    PortContract public implementation;
    TelegraphUpgradeableProxy public proxy;
    PortContract public port;
    MockDestinationContract public mockDestination;
    MockSubnetReceiverContract public mockSubnetReceiver;
    MockERC20 public mockToken;

    // Test accounts
    address public owner;
    address public owner2;
    address public user1;
    address public user2;
    address public signer1;
    address public signer2;
    address public distributionContract;

    // Deployment parameters
    string constant START_CHAIN = "ETH";
    uint256 constant CHAIN_ID = 1;
    string constant TOKEN_NAME = "Telegraph";
    string constant TOKEN_SYMBOL = "MSG";
    address constant ENTRY_ADDRESS = address(0);
    uint256 constant ENTRY_FEE = 1 ether;

    // Private keys for signing (for testing signature validation)
    uint256 privateKey1 = 0x1;
    uint256 privateKey2 = 0x2;
    uint256 privateKey3 = 0x3;

    function setUp() public {
        owner = address(this);
        owner2 = address(0x10);
        user1 = address(0x1);
        user2 = address(0x2);
        signer1 = address(0x100);
        signer2 = address(0x200);
        distributionContract = address(0x1000);

        // Deploy contracts
        proxyDataBuilder = new ProxyDataBuilder();
        implementation = new PortContract();
        bytes memory constructData = proxyDataBuilder.getConstructData();
        proxy = new TelegraphUpgradeableProxy(constructData, address(implementation));
        port = PortContract(payable(address(proxy)));

        // Deploy mock contracts
        mockDestination = new MockDestinationContract();
        mockSubnetReceiver = new MockSubnetReceiverContract();
        mockToken = new MockERC20("TestToken", "TEST");

        // Fund accounts
        vm.deal(distributionContract, 100 ether);
        vm.deal(signer1, 10 ether);
        vm.deal(signer2, 10 ether);
        vm.deal(user1, 10 ether);
        vm.deal(user2, 10 ether);
        
        // Fund users with mock tokens
        mockToken.mint(user1, 1000 ether);
        mockToken.mint(user2, 1000 ether);

        // Set up distribution contract
        port.authorize("setDistributionContract");
        port.setDistributionContract(distributionContract);
    }

    // ============ Helper Functions ============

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
        port.authorize("superAdminAddSigner");
        port.superAdminAddSigner(signer, domain, moniker);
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
        // Generate hash that represents an outbound message
        // The hash should match what nodes would sign in production
        // Format: keccak256(outboundIndex, sender, destination, data, endChain)
        uint256 outboundIdx = port.outboundIndex();
        bytes32 messageHash = keccak256(abi.encodePacked(
            outboundIdx,
            sender,
            destination,
            abi.encode(data),
            endChain
        ));
        
        // Sign the message hash (contract verifies over hashes[i] only, no chainId in hash)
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

    // ============ AuthLib Integration Tests ============

    /// @notice Test: Initialize AuthLib with owners (via proxy constructor)
    function testInitializeAuthLib() public view {
        // AuthLib is initialized during proxy constructor
        // Verify it was initialized correctly
        address[] memory storedOwners = port.getSuperAdmins();
        assertEq(storedOwners.length, 1, "Should have 1 owner after initialization");
        assertEq(storedOwners[0], owner, "Owner should be the deployer");
    }

    /// @notice Test: Authorize function call
    function testAuthorizeFunction() public {
        port.authorize("setChainId");
        
        // Now should be able to call setChainId
        port.setChainId(137);
        assertEq(port.chainId(), 137, "ChainId should be updated");
    }

    /// @notice Test: Authorization expires after 24 hours (block-based)
    function testAuthorizationExpiration() public {
        port.authorize("setChainId");
        
        // Fast forward blocks (24 hours = ~6646 blocks at 13s per block)
        vm.roll(block.number + 6647);
        
        // Authorization should have expired
        vm.expectRevert("Approval has expired");
        port.setChainId(137);
    }

    /// @notice Test: Vote to add new owner
    function testVoteNewOwner() public {
        // With only one owner, adding should work immediately
        port.superAdminVoteNewSuperAdmin(owner2);
        
        address[] memory owners = port.getSuperAdmins();
        assertEq(owners.length, 2, "Should have 2 owners after vote");
        assertEq(owners[1], owner2, "New owner should be added");
    }

    /// @notice Test: Remove owner requires majority vote
    function testRemoveOwner() public {
        // Add second owner first
        port.superAdminVoteNewSuperAdmin(owner2);
        
        // With 2 owners, need potentialOwnerVotes * 2 > ownerCount (i.e., 2 votes)
        // Owner votes to remove owner2 - this won't remove yet (only 1 vote)
        port.superAdminRemoveSuperAdmin(owner2);
        
        // Verify owner2 is still an owner (not enough votes yet)
        address[] memory owners = port.getSuperAdmins();
        assertEq(owners.length, 2, "Owner2 should still be an owner");
        
        // Now owner2 also votes to remove themselves (unlikely but possible)
        vm.prank(owner2);
        port.superAdminRemoveSuperAdmin(owner2);
        
        // Now should be removed
        owners = port.getSuperAdmins();
        assertEq(owners.length, 1, "Owner2 should be removed");
    }

    /// @notice Test: Multi-signature authorization flow
    function testMultiSignatureAuthorization() public {
        // Add second owner
        port.superAdminVoteNewSuperAdmin(owner2);
        
        // Owner authorizes
        port.authorize("setChainId");
        
        // Owner2 also needs to authorize for majority (2/2 = 100% > 50%)
        vm.prank(owner2);
        port.authorize("setChainId");
        
        // Now should be able to call
        port.setChainId(137);
        assertEq(port.chainId(), 137, "ChainId should be updated");
    }

    // ============ Configuration Tests ============

    /// @notice Test: Set entry fees
    function testSetEntryFees() public {
        port.authorize("setEntryFees");
        
        address[] memory feeAddresses = new address[](1);
        feeAddresses[0] = ENTRY_ADDRESS;
        uint256[] memory fees = new uint256[](1);
        fees[0] = 2 ether;
        
        port.setEntryFees(feeAddresses, fees);
        assertEq(port.entryFees(ENTRY_ADDRESS), 2 ether, "Entry fee should be set");
    }

    /// @notice Test: Set chain ID
    function testSetChainId() public {
        port.authorize("setChainId");
        port.setChainId(137);
        assertEq(port.chainId(), 137, "ChainId should be updated");
    }

    /// @notice Test: Set chain type
    function testSetChainType() public {
        port.authorize("setChainType");
        port.setChainType("POLYGON", true);
        assertTrue(port.isMainnet("POLYGON"), "Chain type should be set to mainnet");
    }

    /// @notice Test: Set distribution contract
    function testSetDistributionContract() public {
        address newDistContract = address(0x2000);
        port.authorize("setDistributionContract");
        port.setDistributionContract(newDistContract);
        assertEq(port.distributionContract(), newDistContract, "Distribution contract should be set");
    }

    /// @notice Test: Set price mapping
    function testSetPriceMapping() public {
        port.authorize("setPriceMapping");
        port.setPriceMapping("ETH", "BSC", 0.01 ether);
        assertEq(port.priceMapping("ETH", "BSC"), 0.01 ether, "Price mapping should be set");
    }

    // ============ Signer Management Tests ============

    /// @notice Test: Add first signer (still requires fee on ETH chain)
    function testAddFirstSigner() public {
        // Set entry fee
        port.authorize("setEntryFees");
        address[] memory feeAddresses = new address[](1);
        feeAddresses[0] = ENTRY_ADDRESS;
        uint256[] memory fees = new uint256[](1);
        fees[0] = ENTRY_FEE;
        port.setEntryFees(feeAddresses, fees);

        // On ETH chain, even first signer requires fee payment
        vm.prank(signer1);
        port.addSigner{value: ENTRY_FEE}(
            signer1,
            ENTRY_ADDRESS,
            "signer1.com",
            "Signer 1",
            new uint8[](0),
            new bytes32[](0),
            new bytes32[](0),
            new bytes32[](0)
        );

        address[] memory signers = port.getSigners();
        assertEq(signers.length, 1, "Should have 1 signer");
        assertEq(signers[0], signer1, "First signer should be added");
        assertTrue(port.isValidSigner(signer1), "Signer should be valid");
    }

    /// @notice Test: Add signer with entry fee payment
    function testAddSignerWithEntryFee() public {
        // Set entry fee
        port.authorize("setEntryFees");
        address[] memory feeAddresses = new address[](1);
        feeAddresses[0] = ENTRY_ADDRESS;
        uint256[] memory fees = new uint256[](1);
        fees[0] = ENTRY_FEE;
        port.setEntryFees(feeAddresses, fees);

        uint256 distBalanceBefore = distributionContract.balance;

        // Add signer with fee
        vm.prank(signer1);
        port.addSigner{value: ENTRY_FEE}(
            signer1,
            ENTRY_ADDRESS,
            "signer1.com",
            "Signer 1",
            new uint8[](0),
            new bytes32[](0),
            new bytes32[](0),
            new bytes32[](0)
        );

        // Verify fee was transferred
        assertEq(distributionContract.balance, distBalanceBefore + ENTRY_FEE, "Fee should be transferred");
        
        address[] memory signers = port.getSigners();
        assertEq(signers.length, 1, "Should have 1 signer");
    }

    /// @notice Test: Add signer with excess ETH refund
    function testAddSignerWithRefund() public {
        // Set entry fee
        port.authorize("setEntryFees");
        address[] memory feeAddresses = new address[](1);
        feeAddresses[0] = ENTRY_ADDRESS;
        uint256[] memory fees = new uint256[](1);
        fees[0] = ENTRY_FEE;
        port.setEntryFees(feeAddresses, fees);

        uint256 excessAmount = 0.5 ether;
        uint256 signerBalanceBefore = signer1.balance;

        // Add signer with excess payment
        vm.prank(signer1);
        port.addSigner{value: ENTRY_FEE + excessAmount}(
            signer1,
            ENTRY_ADDRESS,
            "signer1.com",
            "Signer 1",
            new uint8[](0),
            new bytes32[](0),
            new bytes32[](0),
            new bytes32[](0)
        );

        // Verify refund
        assertEq(signer1.balance, signerBalanceBefore - ENTRY_FEE, "Excess should be refunded");
    }

    /// @notice Test: Super admin add signer
    function testSuperAdminAddSigner() public {
        port.authorize("superAdminAddSigner");
        
        vm.expectEmit(true, false, false, true);
        emit PortContract.NewSigner(signer1, "signer1.com");
        
        port.superAdminAddSigner(signer1, "signer1.com", "Signer 1");
        
        address[] memory signers = port.getSigners();
        assertEq(signers.length, 1, "Should have 1 signer");
        assertTrue(port.isValidSigner(signer1), "Signer should be valid");
    }

    /// @notice Test: Super admin remove signer
    function testSuperAdminRemoveSigner() public {
        // Add signer first
        addSignerViaAdmin(signer1, "signer1.com", "Signer 1");
        
        port.authorize("superAdminRemoveSigner");
        
        vm.expectEmit(true, false, false, true);
        emit PortContract.SignerRemoved(signer1);
        
        port.superAdminRemoveSigner(signer1);
        
        assertFalse(port.isValidSigner(signer1), "Signer should be removed");
        address[] memory signers = port.getSigners();
        assertEq(signers.length, 0, "Should have no signers");
    }

    /// @notice Test: Cannot add zero address as signer
    function testCannotAddZeroAddressAsSigner() public {
        port.authorize("setEntryFees");
        address[] memory feeAddresses = new address[](1);
        feeAddresses[0] = ENTRY_ADDRESS;
        uint256[] memory fees = new uint256[](1);
        fees[0] = ENTRY_FEE;
        port.setEntryFees(feeAddresses, fees);

        vm.expectRevert("0 Address cannot be a signer");
        port.addSigner{value: ENTRY_FEE}(
            address(0),
            ENTRY_ADDRESS,
            "test.com",
            "Test",
            new uint8[](0),
            new bytes32[](0),
            new bytes32[](0),
            new bytes32[](0)
        );
    }

    /// @notice Test: Cannot add existing signer
    function testCannotAddExistingSigner() public {
        addSignerViaAdmin(signer1, "signer1.com", "Signer 1");
        
        port.authorize("setEntryFees");
        address[] memory feeAddresses = new address[](1);
        feeAddresses[0] = ENTRY_ADDRESS;
        uint256[] memory fees = new uint256[](1);
        fees[0] = ENTRY_FEE;
        port.setEntryFees(feeAddresses, fees);

        vm.expectRevert("New signer cannot be an existing signer");
        port.addSigner{value: ENTRY_FEE}(
            signer1,
            ENTRY_ADDRESS,
            "signer1.com",
            "Signer 1",
            new uint8[](0),
            new bytes32[](0),
            new bytes32[](0),
            new bytes32[](0)
        );
    }
}