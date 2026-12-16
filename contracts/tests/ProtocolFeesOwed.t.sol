// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";

/// Audit #6: the protocol fee is owed to the Treasury and claimed, never sent
/// during settlement, so a Treasury address USDC refuses cannot stop it.
contract ProtocolFeesOwedTest is FlywheelFixture {
    function test_blockedTreasury_settlementAndDepositsContinue() public {
        // USDC refuses every transfer to the Treasury, as a blacklist would.
        vm.mockCallRevert(address(usdc), abi.encodeWithSelector(IERC20.transfer.selector, treasury), "blacklisted");

        _deposit(10 * USDC);
        _settle(1, LibEntitlement.protocolStateRoot(_emptyRoots()), 10 * USDC);
        assertEq(TreasuryFacet(diamond).protocolFeesOwed(), 2 * USDC, "the 20% is owed");

        // Deposits and the next settlement go through.
        _deposit(5 * USDC);
        _settle(2, LibEntitlement.protocolStateRoot(_emptyRoots()), 5 * USDC);
        assertEq(TreasuryFacet(diamond).protocolFeesOwed(), 3 * USDC);

        vm.expectRevert("blacklisted");
        TreasuryFacet(diamond).claimProtocolFees();

        // Owed fees are not spare: rescue can't take them.
        assertEq(TreasuryFacet(diamond).rescuableBalance(address(usdc)), 0, "fees owed are not rescuable");
        assertEq(TreasuryFacet(diamond).obligations(address(usdc)), usdc.balanceOf(diamond), "every USDC held is owed (audit.sh)");

        // Moving the Treasury lets the fees out.
        address payable moved = payable(address(0x7EA6));
        TreasuryFacet(diamond).setTreasury(moved);
        assertEq(TreasuryFacet(diamond).claimProtocolFees(), 3 * USDC);
        assertEq(usdc.balanceOf(moved), 3 * USDC, "every fee reaches the new Treasury");
        assertEq(TreasuryFacet(diamond).protocolFeesOwed(), 0);
    }

    function test_claimWithNothingOwedReverts() public {
        vm.expectRevert("no fees owed");
        TreasuryFacet(diamond).claimProtocolFees();
    }

    function test_anyoneCanClaim_onlyToTheTreasury() public {
        _deposit(10 * USDC);
        _settle(1, LibEntitlement.protocolStateRoot(_emptyRoots()), 10 * USDC);
        vm.prank(address(0xBAD));
        TreasuryFacet(diamond).claimProtocolFees();
        assertEq(usdc.balanceOf(address(0xBAD)), 0);
        assertEq(usdc.balanceOf(treasury), 2 * USDC);
    }
}
