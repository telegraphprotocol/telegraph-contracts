// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./adversarial/AdvBase.sol";

/// The validator stake token is whatever setMachina names (undecided at
/// launch): the minimum is one whole token at its decimals, and stake held in
/// USDC counts in USDC's obligations.
contract ValidatorStakeTokenTest is AdvBase {
    address internal manager = address(0xAAA1); // the address PUBKEY/POP were signed for
    address internal operator = address(0xB0B1);
    bytes internal constant PUBKEY =
        hex"000000000000000000000000000000000d1af757318b1e5252e3b7e3577b8f7970c4b3b93f4c26a1577552873290ca7729347e60e1072e91bfd11868d9ec67940000000000000000000000000000000019d6f140754a81449a6ec576db809d7b0f2977d6cba4523cbaa76e8102c6c068762b41be2a4550fc4131daa7c4a943170000000000000000000000000000000004b5fcf40b2e41c2aad63c46352953777423edd63f6488907fd45b3425cd18de08859160ff4f495e63667dc5ca7bf8930000000000000000000000000000000016b2591fd3a853aa32cf2d80219651c6565a3440f875b380d50e355abb774f1a3dff9db7acb8e98f3e5aac3de54b6084";
    bytes internal constant POP =
        hex"000000000000000000000000000000000770a0131915a7fcb6898fccba3c7c6dc3ea6a2a24661bfc338f21bfde29528ffcbcdb35bd9909a9c19b103790235b500000000000000000000000000000000006f3de956b4b33d7ad1e67e834e9750a3e4b620a59ba0f97b4dd3bebc9ca298a8e025e10cf5eee7e73a03294dfb5bb24";

    function test_usdcStake_oneUsdcMinimum_countedAsOwed() public {
        vm.startPrank(owner);
        AdminFacet(diamond).setMachina(address(usdc));
        ValidatorRegistryFacet(diamond).approveValidatorSeat(manager, true);
        vm.stopPrank();
        assertEq(ValidatorRegistryFacet(diamond).validatorMinStake(), 1e6);

        uint256 owed = TreasuryFacet(diamond).obligations(address(usdc));
        usdc.mint(manager, 1e6);
        vm.prank(operator);
        ValidatorRegistryFacet(diamond).approveOperatorManager(manager);
        vm.startPrank(manager);
        usdc.approve(diamond, 1e6);
        vm.expectRevert("stake below minimum");
        ValidatorRegistryFacet(diamond).registerValidatorProfile(operator, PUBKEY, POP, 1e6 - 1);
        ValidatorRegistryFacet(diamond).registerValidatorProfile(operator, PUBKEY, POP, 1e6);
        vm.stopPrank();
        assertTrue(ValidatorRegistryFacet(diamond).isActiveValidator(operator));
        assertEq(TreasuryFacet(diamond).obligations(address(usdc)), owed + 1e6, "the stake is owed");
    }

    function test_eighteenDecimalToken_oneTokenMinimum() public {
        SimpleERC20 stake = new SimpleERC20("Stake", "STK", 18);
        vm.prank(owner);
        AdminFacet(diamond).setMachina(address(stake));
        assertEq(ValidatorRegistryFacet(diamond).validatorMinStake(), 1 ether);
    }
}
