// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./LibGasRefund.sol";

/// @title LibGasRefundOps
/// @notice LibGasRefund.refund as a linked library (delegatecall on the
/// diamond's storage, the caller's msg.sender), for a facet too close to the
/// one-transaction deploy limit to inline it (scripts/mainnet/check-deploy-gas.py).
library LibGasRefundOps {
    /// @param used gas the facet spent, measured there: in here gasleft() is short
    /// the 1/64 the delegatecall holds back, which would be refunded as used.
    function refund(uint256 used) external {
        LibGasRefund.refund(gasleft() + used);
    }
}
