// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../adversarial/AdvBase.sol";

/// Minimal PoC template. AdvBase deploys a mainnet-shaped diamond (chain id 1,
/// DeployProd's facets and cut, owner/node/guardian set). Copy this file,
/// rename the contract, and replace the two tests with your attack.
contract AuditPoC is AdvBase {
    /// Access control: an outsider cannot pause.
    function test_outsiderCannotPause() public {
        vm.prank(attacker);
        vm.expectRevert("not the owner");
        SettlementFacet(diamond).setPaused(true);
        assertFalse(SettlementFacet(diamond).paused());
    }

    /// Money: a deposit leaves the diamond holding at least what it owes.
    function test_depositIsBacked() public {
        _fund(victim, 100 * USDC);
        vm.prank(victim);
        LedgerFacet(diamond).depositUSDC(100 * USDC);

        assertEq(usdc.balanceOf(diamond), 100 * USDC);
        assertGe(usdc.balanceOf(diamond), TreasuryFacet(diamond).obligations(address(usdc)));
    }

    /// Stateless fuzz: any deposit up to the uint64 account limit is booked 1:1.
    function testFuzz_depositBooked(uint64 amount) public {
        amount = uint64(bound(amount, 1, 1_000_000 * USDC));
        _fund(victim, amount);
        vm.prank(victim);
        LedgerFacet(diamond).depositUSDC(amount);
        (uint256 deposited,,,) = LedgerFacet(diamond).ledgerAccount(victim);
        assertEq(deposited, amount);
    }
}
