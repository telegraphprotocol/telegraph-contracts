// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

/// SettleSink — a minimal receiver for x402 settle-limit testing on Base Sepolia.
///
/// USDC lands here via EIP-3009 `transferWithAuthorization(payTo = this)` relayed
/// by the facilitator. A plain ERC-20 transfer just credits this address's
/// balance, so no receive hook is needed. When the test is done the deployer
/// (owner) sweeps the whole balance back with `claim()`.
interface IERC20Min {
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

contract SettleSink {
    address public immutable owner;

    constructor() {
        owner = msg.sender;
    }

    /// Sweep this contract's full `token` balance to `to`. Owner only.
    function claim(address token, address to) external returns (uint256 amount) {
        require(msg.sender == owner, "not owner");
        IERC20Min t = IERC20Min(token);
        amount = t.balanceOf(address(this));
        require(t.transfer(to, amount), "transfer failed");
    }
}
