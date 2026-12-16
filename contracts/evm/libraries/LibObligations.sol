// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";

/// @title LibObligations
/// @notice The stake token the diamond holds for others: validator stake (staked
/// or unbonding). Registration is closed at launch, so this is 0. The rescue bound
/// and the stake token setter both read it.
library LibObligations {
    /// ponytail: walks validatorList (≤256), so the unbonding claim of a validator
    /// evicted from a full list is not counted; eviction needs 256 registrations,
    /// impossible while registration is closed (the default: owner-only). Keep a
    /// running stake total if the owner opens it (validatorRegistrationOpen).
    function machina(DiamondStorage.AppStorage storage ds) internal view returns (uint256 owed) {
        for (uint256 i = 0; i < ds.validatorList.length; i++) {
            address m = ds.validatorList[i];
            owed += ds.validatorsByManager[m].stakedMachina + ds.pendingUnbonds[m].amount;
        }
    }
}
