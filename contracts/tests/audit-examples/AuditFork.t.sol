// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";

interface ILive {
    function owner() external view returns (address);
    function paused() external view returns (bool);
    function usdcToken() external view returns (address);
    function obligations(address token) external view returns (uint256);
    function facetAddresses() external view returns (address[] memory);
    function setPaused(bool p) external;
}

interface IBal {
    function balanceOf(address) external view returns (uint256);
}

/// Reads and local attacks against the live Sepolia diamond, on a fork only.
/// Skipped unless the chain is Sepolia:
///   forge test --match-path 'tests/audit-examples/AuditFork.t.sol' --fork-url "$SEPOLIA_RPC"
/// Nothing is sent to the real network: the fork keeps every write in memory.
contract AuditFork is Test {
    ILive internal constant LIVE = ILive(0x72a70e949362670Bf8bceAd24eFC5b8f950aa08b);

    function setUp() public {
        vm.skip(block.chainid != 11155111);
    }

    function test_liveMatchesDeploymentRecord() public view {
        assertEq(LIVE.owner(), 0xC0A3FB6d3F1f4B54617d29ffbdA4663Af5F96e2e);
        assertEq(LIVE.usdcToken(), 0xcc194e1a843B658526D0D5C431f670028582Ae17);
        assertEq(LIVE.facetAddresses().length, 20);
    }

    function test_liveHoldsAtLeastItsObligations() public view {
        address usdc = LIVE.usdcToken();
        assertGe(IBal(usdc).balanceOf(address(LIVE)), LIVE.obligations(usdc));
    }

    function test_forkOutsiderCannotPause() public {
        vm.prank(address(0xBAD));
        vm.expectRevert("not the owner");
        LIVE.setPaused(true);
        assertFalse(LIVE.paused());
    }
}
