// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../adversarial/AdvBase.sol";

/// Random users deposit, request and cancel withdrawals. Only calls on this
/// contract are fuzzed (targetContract), so every call is a valid user action.
contract MiniHandler is Test {
    address internal immutable diamond;
    SimpleERC20 internal immutable usdc;
    address[3] internal actors = [address(0x1000), address(0x2000), address(0x3000)];
    uint256 public deposited; // ghost: everything the handler put in

    constructor(address d, address token) {
        (diamond, usdc) = (d, SimpleERC20(token));
    }

    function deposit(uint256 who, uint256 amount) external {
        address u = actors[who % 3];
        amount = bound(amount, 1, 1_000 * 1e6);
        usdc.mint(u, amount);
        vm.startPrank(u);
        usdc.approve(diamond, amount);
        LedgerFacet(diamond).depositUSDC(amount);
        vm.stopPrank();
        deposited += amount;
    }

    function requestWithdraw(uint256 who, uint256 amount) external {
        vm.prank(actors[who % 3]);
        LedgerFacet(diamond).requestWithdraw(bound(amount, 1, 2_000 * 1e6));
    }

    function cancelWithdraw(uint256 who) external {
        vm.prank(actors[who % 3]);
        try LedgerFacet(diamond).cancelWithdraw() {} catch {}
    }
}

contract AuditInvariant is AdvBase {
    MiniHandler internal h;

    function setUp() public override {
        super.setUp();
        h = new MiniHandler(diamond, address(usdc));
        targetContract(address(h));
    }

    /// The diamond holds at least what it owes.
    function invariant_solvent() public view {
        assertGe(usdc.balanceOf(diamond), TreasuryFacet(diamond).obligations(address(usdc)));
    }

    /// Nothing but deposits moved USDC in, and no withdrawal has executed.
    function invariant_balanceEqualsDeposits() public view {
        assertEq(usdc.balanceOf(diamond), h.deposited());
    }
}
