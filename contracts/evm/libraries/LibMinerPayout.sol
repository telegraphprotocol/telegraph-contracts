// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";

/// @title LibMinerPayout
/// @notice Where a miner's MACHINA goes: the one definition SettlementFacet's
/// `minerPayout` view and EntitlementFacet's miner claim both use (audit MF-02).
library LibMinerPayout {
    /// @dev The `feeAddress` supplied at registration, unless the miner's own
    /// registrant has redirected it (SettlementFacet.setMinerPayoutAddress).
    function payoutOf(DiamondStorage.AppStorage storage ds, uint256 registrationId) internal view returns (address) {
        address override_ = ds.minerPayoutAddress[bytes32(registrationId)];
        if (override_ != address(0)) return override_;
        return ds.minerRecords[registrationId].feeAddress;
    }
}
