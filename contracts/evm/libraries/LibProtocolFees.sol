// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

/// @title LibProtocolFees
/// @notice USDC protocol fees owed to the Treasury (audit #6). A fee is counted
/// here when it is charged and paid out by TreasuryFacet.claimProtocolFees, so
/// a Treasury address USDC refuses (a blacklist) cannot stop settlement,
/// deposits or jobs; it only delays the claim until setTreasury moves it.
library LibProtocolFees {
    bytes32 internal constant POSITION = keccak256("telegraph.protocolfees.v1");

    struct Layout {
        uint256 owed;
    }

    event ProtocolFeeAccrued(uint256 amount, uint256 owed);

    function layout() internal pure returns (Layout storage l) {
        bytes32 position = POSITION;
        assembly {
            l.slot := position
        }
    }

    function accrue(uint256 amount) internal {
        if (amount == 0) return;
        Layout storage l = layout();
        l.owed += amount;
        emit ProtocolFeeAccrued(amount, l.owed);
    }
}
