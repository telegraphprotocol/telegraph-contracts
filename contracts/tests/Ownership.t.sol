// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "./DiamondTestHelper.sol";
import "../evm/libraries/DiamondStorage.sol";
import "../evm/libraries/LibDiamond.sol";

/// The diamond's one owner (ERC-173) with a two-step transfer, as OZ
/// Ownable2Step: the owner names a pending owner, who takes over only by
/// accepting. 0 cancels; there is no renounce.
contract OwnershipTest is Test {
    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    DiamondTestHelper internal helper;
    address internal diamond;
    address internal owner = address(0x0A11CE);
    address internal next = address(0x5AFE);
    address internal stranger = address(0x5713A9);

    function setUp() public {
        helper = new DiamondTestHelper();
        diamond = address(helper.deployDiamond(owner));
        helper.initializeDiamond(diamond, owner);
    }

    function _admin() internal view returns (AdminFacet) {
        return AdminFacet(diamond);
    }

    function test_transferStartsAndAcceptFinishes() public {
        vm.expectEmit(true, true, false, false, diamond);
        emit OwnershipTransferStarted(owner, next);
        vm.prank(owner);
        _admin().transferOwnership(next);
        assertEq(_admin().owner(), owner, "nothing moves until accepted");
        assertEq(_admin().pendingOwner(), next);
        vm.prank(owner);
        _admin().setStartChain("still the owner");

        vm.expectEmit(true, true, false, false, diamond);
        emit OwnershipTransferred(owner, next);
        vm.prank(next);
        _admin().acceptOwnership();
        assertEq(_admin().owner(), next);
        assertEq(_admin().pendingOwner(), address(0), "pending cleared");

        vm.prank(owner);
        vm.expectRevert("not the owner");
        _admin().setStartChain("old owner");
        vm.prank(next);
        _admin().setStartChain("new owner");
    }

    function test_onlyTheOwnerTransfers() public {
        vm.prank(stranger);
        vm.expectRevert("not the owner");
        _admin().transferOwnership(stranger);

        vm.prank(owner);
        _admin().transferOwnership(next);
        vm.prank(next); // the pending owner has no power yet
        vm.expectRevert("not the owner");
        _admin().transferOwnership(next);
    }

    function test_onlyThePendingOwnerAccepts() public {
        vm.prank(owner); // nothing pending: nobody accepts
        vm.expectRevert("not the pending owner");
        _admin().acceptOwnership();
        vm.prank(stranger);
        vm.expectRevert("not the pending owner");
        _admin().acceptOwnership();

        vm.prank(owner);
        _admin().transferOwnership(next);
        vm.prank(stranger);
        vm.expectRevert("not the pending owner");
        _admin().acceptOwnership();
        vm.prank(owner);
        vm.expectRevert("not the pending owner");
        _admin().acceptOwnership();
    }

    function test_aSecondTransferReplacesTheFirst_andZeroCancels() public {
        vm.startPrank(owner);
        _admin().transferOwnership(stranger);
        _admin().transferOwnership(next);
        vm.stopPrank();
        assertEq(_admin().pendingOwner(), next);
        vm.prank(stranger);
        vm.expectRevert("not the pending owner");
        _admin().acceptOwnership();

        vm.prank(owner);
        _admin().transferOwnership(address(0));
        assertEq(_admin().pendingOwner(), address(0));
        vm.prank(next);
        vm.expectRevert("not the pending owner");
        _admin().acceptOwnership();
        assertEq(_admin().owner(), owner);
    }

    function test_noRenounceIsRouted() public {
        (bool ok, bytes memory ret) = diamond.call(abi.encodeWithSignature("renounceOwnership()"));
        assertFalse(ok);
        assertEq(ret, abi.encodeWithSignature("Error(string)", "Diamond: Function does not exist"));
    }

    /// Any sequence of transfers, cancels and accepts by anyone leaves a
    /// non-zero owner, and the one the model expects. (address(0) never sends
    /// a transaction, so it is not a caller here.)
    function testFuzz_ownerIsNeverZero(uint8[16] calldata ops, address[16] calldata who) public {
        address expOwner = owner;
        address expPending;
        for (uint256 i = 0; i < ops.length; i++) {
            uint8 op = ops[i] % 4;
            if (op == 0) {
                vm.prank(expOwner);
                _admin().transferOwnership(who[i]);
                expPending = who[i];
            } else if (op == 1) {
                vm.prank(expOwner);
                _admin().transferOwnership(address(0));
                expPending = address(0);
            } else if (op == 2 && expPending != address(0)) {
                vm.prank(expPending);
                _admin().acceptOwnership();
                (expOwner, expPending) = (expPending, address(0));
            } else {
                address caller = who[i] == address(0) ? stranger : who[i];
                vm.prank(caller);
                (bool ok,) = diamond.call(abi.encodeCall(AdminFacet.acceptOwnership, ()));
                assertEq(ok, caller == expPending);
                if (ok) (expOwner, expPending) = (caller, address(0));
            }
            assertEq(_admin().owner(), expOwner);
            assertEq(_admin().pendingOwner(), expPending);
            assertTrue(_admin().owner() != address(0));
        }
    }

    /// Storage: the retired auth struct is an exact 9-slot gap, so every later
    /// AppStorage field keeps its slot (isMainnet at base + 32, as before), and
    /// pendingOwner is appended after contractOwner in LibDiamond's struct.
    function test_layoutIsUnmoved() public {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        uint256 base = uint256(keccak256("diamond.telegraph.port.storage"));
        ds.distributionContract = address(0xD15);
        assertEq(vm.load(address(this), bytes32(base + 20)), bytes32(uint256(uint160(0xD15))));
        ds.__retiredAuth[0] = 1;
        ds.__retiredAuth[8] = 9;
        assertEq(uint256(vm.load(address(this), bytes32(base + 23))), 1);
        assertEq(uint256(vm.load(address(this), bytes32(base + 31))), 9);
        ds.isMainnet["k"] = true;
        assertEq(uint256(vm.load(address(this), keccak256(abi.encodePacked("k", base + 32)))), 1);

        uint256 dbase = uint256(keccak256("diamond.standard.diamond.storage"));
        LibDiamond.setContractOwner(address(0xC0));
        LibDiamond.diamondStorage().pendingOwner = address(0xC1);
        assertEq(vm.load(address(this), bytes32(dbase + 4)), bytes32(uint256(uint160(0xC0))));
        assertEq(vm.load(address(this), bytes32(dbase + 5)), bytes32(uint256(uint160(0xC1))));
    }
}
