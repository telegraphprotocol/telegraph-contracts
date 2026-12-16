// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibParams.sol";
import "./LibDiamond.sol";
import "./LibBounds.sol";

/// @title LibParamsOps
/// @notice AdminFacet.setProtocolParams. A linked library run through
/// delegatecall on the diamond's storage with the caller's msg.sender;
/// separate only so every piece deploys in one transaction under EIP-7825.
library LibParamsOps {
    // Same signature as AdminFacet's (LibParams.ProtocolParamsSet).
    event ProtocolParamsSet(LibParams.Params params);

    /// @notice Set every protocol parameter at once, each within its bounds
    /// (LibParams.check). Owner only.
    function setProtocolParams(LibParams.Params memory p) external {
        LibDiamond.enforceIsContractOwner();
        LibParams.check(p);
        (,,, uint256 minMiner) = LibBounds.get();
        require(10_000 - uint256(p.validatorBps) - p.evaluatorBps >= minMiner, "miner share below the bound");
        LibParams.Layout storage l = LibParams.layout();
        l.params = p;
        l.set = true;
        l.version = LibParams.VERSION;
        emit ProtocolParamsSet(p);
    }
}
