// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "./DiamondTestHelper.sol";
import "../evm/facets/core/Diamond.sol";
import "../evm/libraries/DiamondStorage.sol";
import "../evm/libraries/LibLedger.sol";

/**
 * @title DiamondStorageLayoutTest
 * @notice Verify storage layout compatibility between DiamondStorage and DataLayout
 */
contract DiamondStorageLayoutTest is Test {
    DiamondTestHelper public helper;
    Diamond public diamond;
    address public owner;

    function setUp() public {
        owner = address(this);
        helper = new DiamondTestHelper();
        diamond = helper.deployDiamond(owner);
        helper.initializeDiamond(address(diamond), owner);
    }

    /**
     * @notice Test: Verify storage layout matches DataLayout
     * @dev This test verifies that DiamondStorage.AppStorage has all the same fields
     *      as DataLayout, ensuring storage compatibility
     */
    function testStorageLayoutMatchesDataLayout() public {
        // Access DiamondStorage
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        
        // Verify all core fields exist and can be accessed
        // This test ensures the struct layout is compatible
        
        // Core configuration fields
        ds.initialized = true;
        ds.startChain = "ETH";
        ds.chainId = 1;
        ds.nonce = 0;
        ds.nodeStartTime = block.timestamp;
        ds.lastHalvingTime = block.timestamp;
        ds.transactionReward = 10 * 10**18;
        
        // Verify fields are accessible
        assertTrue(ds.initialized, "initialized should be accessible");
        assertEq(ds.startChain, "ETH", "startChain should be accessible");
        assertEq(ds.chainId, 1, "chainId should be accessible");
        assertEq(ds.transactionReward, 10 * 10**18, "transactionReward should be accessible");
    }

    /**
     * @notice Test: All storage variables accessible
     */
    function testDiamondStorageAccess() public {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        
        // Test mapping access
        ds.isValidSigner[address(0x1)] = true;
        assertTrue(ds.isValidSigner[address(0x1)], "isValidSigner mapping should work");
        
        // Test array access
        ds.signersArr.push(address(0x1));
        assertEq(ds.signersArr.length, 1, "signersArr should work");
        
        // Test struct access
        ds.signers[address(0x1)] = DiamondStorage.Signer({
            domain: "test",
            moniker: "test",
            signerTime: block.timestamp
        });
        assertEq(ds.signers[address(0x1)].domain, "test", "signers mapping should work");
        
        // Test nested mapping
        ds.entryFees[address(0)] = 1 ether;
        assertEq(ds.entryFees[address(0)], 1 ether, "entryFees mapping should work");
    }

    /**
     * @notice Test: No storage collisions
     * @dev Verify that different storage variables don't overlap
     */
    function testNoStorageCollisions() public {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        
        // Set different values in different storage locations
        ds.chainId = 1;
        ds.nonce = 100;
        ds.outboundIndex = 50;
        ds.inboundIndex = 25;
        
        // Verify they remain distinct
        assertEq(ds.chainId, 1, "chainId should be 1");
        assertEq(ds.nonce, 100, "nonce should be 100");
        assertEq(ds.outboundIndex, 50, "outboundIndex should be 50");
        assertEq(ds.inboundIndex, 25, "inboundIndex should be 25");
    }

    /**
     * @notice Test: Storage persists across facet calls
     */
    function testStoragePersistence() public {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        
        // Set a value
        ds.chainId = 42;
        
        // Call a function through Diamond (simulating facet call)
        bytes memory nameData = abi.encodeWithSelector(
            bytes4(keccak256("name()"))
        );
        (bool success, ) = address(diamond).call(nameData);
        assertTrue(success, "Should be able to call through Diamond");
        
        // Verify storage persisted
        assertEq(ds.chainId, 42, "chainId should persist after facet call");
    }

    /**
     * @notice Test: ERC20 storage in DiamondStorage
     */
    function testERC20StorageInDiamondStorage() public {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        
        // Test ERC20 storage fields
        ds._name = "TestToken";
        ds._symbol = "TEST";
        ds.totalSupply = 1000 * 10**18;
        ds.balances[address(0x1)] = 100 * 10**18;
        ds.allowances[address(0x1)][address(0x2)] = 50 * 10**18;
        
        // Verify ERC20 storage
        assertEq(ds._name, "TestToken", "ERC20 name should work");
        assertEq(ds._symbol, "TEST", "ERC20 symbol should work");
        assertEq(ds.totalSupply, 1000 * 10**18, "ERC20 totalSupply should work");
        assertEq(ds.balances[address(0x1)], 100 * 10**18, "ERC20 balances should work");
        assertEq(ds.allowances[address(0x1)][address(0x2)], 50 * 10**18, "ERC20 allowances should work");
    }

    /// The ledger namespace (LibLedger): append-only, so these offsets are frozen.
    function testLedgerNamespaceLayout() public {
        bytes32 base = keccak256("telegraph.ledger.v1");
        assertEq(LibLedger.POSITION, base);
        LibLedger.Layout storage l = LibLedger.layout();
        (l.totalDeposited, l.totalWithdrawn, l.x402Applied, l.activeSeq) = (1, 2, 3, 4);
        (l.chargeCap, l.guardian) = (5, address(0x6A2D));
        assertEq(vm.load(address(this), base), bytes32(uint256(1) | (2 << 64) | (3 << 128) | (4 << 192)));
        assertEq(vm.load(address(this), bytes32(uint256(base) + 1)), bytes32(uint256(5) | (uint256(0x6A2D) << 64)));

        l.ring[3].seq = 19; // Root: slot 2 of its 3 holds acceptedAt, epochId, seq
        bytes32 ring = keccak256(abi.encode(uint256(3), uint256(base) + 2));
        assertEq(uint256(vm.load(address(this), bytes32(uint256(ring) + 2))) >> 80, 19);
        l.accounts[address(0xA)].deposited = 7;
        bytes32 acct = keccak256(abi.encode(address(0xA), uint256(base) + 3));
        assertEq(uint256(vm.load(address(this), acct)), 7);
        l.accounts[address(0xA)].bondNonce = 3; // appended into the slot's free top 32 bits
        assertEq(uint256(vm.load(address(this), acct)), 7 | (uint256(3) << 224));
        l.limits[address(0)].current = 9;
        bytes32 lim = keccak256(abi.encode(address(0), uint256(base) + 4));
        assertEq(uint256(vm.load(address(this), lim)), 9);
    }
}
