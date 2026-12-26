// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";

/// @title LibObligations
/// @notice The stake token the diamond holds for others: validator stake (staked
/// or unbonding). Registration is closed at launch, so this is 0. The rescue bound
/// and the stake token setter both read it.
library LibObligations {
    /// Unbond claims of validators evicted from the list (GHSA-5w4g): the walk
    /// below no longer sees them. Its own storage slot, apart from AppStorage.
    bytes32 private constant EVICTED_UNBONDS = keccak256("telegraph.obligations.evicted-unbond.v1");

    function _evicted() private pure returns (uint256[1] storage t) {
        bytes32 position = EVICTED_UNBONDS;
        assembly {
            t.slot := position
        }
    }

    function addEvictedUnbond(uint256 amount) internal {
        _evicted()[0] += amount;
    }

    function subEvictedUnbond(uint256 amount) internal {
        uint256[1] storage t = _evicted();
        t[0] = t[0] > amount ? t[0] - amount : 0; // claims evicted before this slot existed were never added
    }

    /// Walks validatorList (≤256), plus the claims of evicted validators.
    function machina(DiamondStorage.AppStorage storage ds) internal view returns (uint256 owed) {
        owed = _evicted()[0];
        for (uint256 i = 0; i < ds.validatorList.length; i++) {
            address m = ds.validatorList[i];
            owed += ds.validatorsByManager[m].stakedMachina + ds.pendingUnbonds[m].amount;
        }
    }
}
