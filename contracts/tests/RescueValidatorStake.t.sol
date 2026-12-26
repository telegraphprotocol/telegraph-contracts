// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "./ValidatorRegistryFacet.t.sol";
import "../evm/facets/TreasuryFacet.sol";

contract StakeRescueHarness is ValidatorRegistryHarness, TreasuryFacet {}

/// The owner's bounded rescue must never take validator stake, staked or unbonding.
contract RescueValidatorStakeTest is Test {
    StakeRescueHarness internal h;
    SimpleERC20 internal machina;
    address internal validator = address(uint160(0xD000000)); // first __fillDummyValidators manager

    function setUp() public {
        h = new StakeRescueHarness();
        machina = new SimpleERC20("Stake", "STK", 18);
        h.__setMachinaToken(address(machina));
        h.__setOwner(address(this));
        h.__fillDummyValidators(1, 7 ether);
        machina.mint(address(h), 7 ether + 5 ether); // the stake, plus 5 of real surplus
    }

    function test_RescueLeavesStakedAndUnbondingStake() public {
        assertEq(h.rescuableBalance(address(machina)), 5 ether, "stake is not surplus");
        vm.expectRevert("exceeds unobligated balance");
        h.rescueERC20(address(machina), address(this), 5 ether + 1);

        vm.prank(validator);
        h.initiateUnbond();
        assertEq(h.rescuableBalance(address(machina)), 5 ether, "unbonding stake is still owed");

        h.rescueERC20(address(machina), address(this), 5 ether);
        assertEq(h.rescuableBalance(address(machina)), 0);

        vm.warp(block.timestamp + 21 days);
        vm.prank(validator);
        h.withdraw();
        assertEq(machina.balanceOf(validator), 7 ether, "validator gets the whole stake back");
    }

    /// GHSA-5w4g: an evicted validator's unbond claim stays owed until withdrawn.
    function test_EvictedUnbondStaysOwed() public {
        vm.prank(validator);
        h.initiateUnbond();
        h.__evictLowestStaked(1 ether);
        assertEq(h.rescuableBalance(address(machina)), 5 ether, "the evicted claim is still owed");
        vm.expectRevert("exceeds unobligated balance");
        h.rescueERC20(address(machina), address(this), 5 ether + 1);

        vm.warp(block.timestamp + 21 days);
        vm.prank(validator);
        h.withdraw();
        assertEq(machina.balanceOf(validator), 7 ether);
        assertEq(h.rescuableBalance(address(machina)), 5 ether);
    }
}
