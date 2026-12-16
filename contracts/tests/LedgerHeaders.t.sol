// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "./LedgerHeaders.sol";

/// The test headers cut off at the block time after a warp, not at a
/// block.timestamp the optimizer kept from before it (via-IR gotcha).
contract LedgerHeadersTest is Test {
    function test_cutoffIsTheWarpedTime() public {
        vm.warp(1_000_000);
        assertEq(LedgerHeaders.empty().cutoff, 1_000_000, "empty");
        vm.warp(2_000_000);
        assertEq(LedgerHeaders.oneLeaf(address(1), 1, 0).cutoff, 2_000_000, "one leaf");
        vm.warp(3_000_000);
        assertEq(LedgerHeaders.empty().cutoff, 3_000_000, "empty again");
    }
}
