// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "../evm/examples/AllSubnetsCallbackContract.sol";

/// Talha's audit finding 16: the example consumer must take answers only from the diamond.
contract AllSubnetsCallbackTest is Test {
    address internal constant DIAMOND = address(0xD1A);
    AllSubnetsCallbackContract internal c;

    function setUp() public {
        c = new AllSubnetsCallbackContract(DIAMOND);
    }

    function test_strangerCannotDeliverAnAnswer() public {
        OnChainData memory d;
        vm.prank(address(0xBAD));
        vm.expectRevert(bytes("not telegraph"));
        c.subnetMessage(1, false, d, "x");
    }

    function test_diamondCanDeliverAnAnswer() public {
        OnChainData memory d;
        vm.prank(DIAMOND);
        c.subnetMessage(1, false, d, "x");
        assertEq(c.subnetStatus(0), "error: x");
    }
}
