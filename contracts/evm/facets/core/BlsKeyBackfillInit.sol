// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../../libraries/LibValidatorHandoffOps.sol";

/// @notice diamondCut `_init` of the upgrade that brings in one-BLS-key-per-seat:
/// marks the keys already seated, which the new code would otherwise not see.
contract BlsKeyBackfillInit {
    address private immutable self = address(this);

    function init() external {
        require(address(this) != self, "BlsKeyBackfillInit: delegatecall only");
        LibValidatorHandoffOps.backfillKeys();
    }
}
