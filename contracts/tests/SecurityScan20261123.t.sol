// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "./LedgerFacet.t.sol";

/// Regression tests for the 2026-11-23 security scan (ported from its local proofs).
contract SecurityScan20261123LedgerTest is LedgerFacetTest {
    address internal thief = address(0xBAD); // a wallet the node key controls

    /// #45: with a charge cap set, the node key can no longer credit its own
    /// wallet with the unbooked x402 USDC in one root: credits count in the cap.
    function test_creditsCountInTheChargeCap() public {
        L.setLedgerChargeCap(1); // 1 micro-USDC per root
        _fund(alice, 50 * USDC);
        usdc.mint(diamond, 100 * USDC); // x402 receipts, not booked yet
        _expectSubmitRevert(_h(_leaf(thief, 0, 100 * USDC), 0), "ledger: charge cap exceeded");
        // An honest credit inside the cap is still accepted.
        _submit(_h(_leaf(thief, 0, 1), 0));
    }

    /// #47: x402 USDC that arrived but no root has booked reads as surplus, so
    /// rescueERC20 refuses the settlement token until x402 is credited on chain.
    function test_rescueRefusesTheSettlementToken() public {
        usdc.mint(diamond, 100 * USDC); // x402 receipts, not booked yet
        vm.expectRevert("rescue: not the settlement token");
        TreasuryFacet(diamond).rescueERC20(address(usdc), address(this), 1);
    }
}
