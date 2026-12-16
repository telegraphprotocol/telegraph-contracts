// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibMinerBond.sol";
import "./LibDiamond.sol";

/// @title LibEntityBondOps
/// @notice IntentRegistryFacet's fixed-value bonds besides the adapter's: the
/// material contributor bond, and the owner setting of both USD amounts. A
/// linked library run through delegatecall on the diamond's storage with the
/// caller's msg.sender; separate only so every piece deploys in one transaction
/// under EIP-7825. See LibMinerBond for the bond rules.
library LibEntityBondOps {
    // Same signatures as IntentRegistryFacet's, so the logs are identical.
    event EntityBondPosted(address indexed from, uint256 indexed registrationId, uint256 usdc);
    event EntityBondReleased(address indexed to, uint256 usdc, uint64 unlockAt);
    event EntityBondsSet(uint64 adapterUsd, uint64 contributorUsd);

    /// @notice bondContributor: the USD-fixed amount, in USDC.
    function bondContributor() external returns (uint256 usdc) {
        LibMinerBond.Layout storage b = LibMinerBond.layout();
        require(b.contributorUsd > 0, "no contributor bond set");
        require(b.contributorUsdc[msg.sender] == 0, "already bonded");
        usdc = LibMinerBond.post(b, msg.sender, b.contributorUsd);
        b.contributorUsdc[msg.sender] = usdc;
        emit EntityBondPosted(msg.sender, 0, usdc);
    }

    /// @notice unbondContributor: the USDC posted, withdrawable after the
    /// release delay.
    function unbondContributor() external {
        LibMinerBond.Layout storage b = LibMinerBond.layout();
        uint256 usdc = b.contributorUsdc[msg.sender];
        require(usdc > 0, "not bonded");
        b.contributorUsdc[msg.sender] = 0;
        emit EntityBondReleased(msg.sender, usdc, LibMinerBond.release(b, msg.sender, usdc));
    }

    function setEntityBonds(uint64 adapterUsd, uint64 contributorUsd) external {
        LibDiamond.enforceIsContractOwner();
        LibMinerBond.Layout storage b = LibMinerBond.layout();
        (b.adapterUsd, b.contributorUsd) = (adapterUsd, contributorUsd);
        emit EntityBondsSet(adapterUsd, contributorUsd);
    }

    /// @notice entityBonds: the USD amounts, paid in USDC at face value.
    function entityBonds()
        external
        view
        returns (uint64 adapterUsd, uint64 contributorUsd, uint256 adapterUsdc, uint256 contributorUsdc)
    {
        LibMinerBond.Layout storage b = LibMinerBond.layout();
        (adapterUsd, contributorUsd) = (b.adapterUsd, b.contributorUsd);
        adapterUsdc = adapterUsd;
        contributorUsdc = contributorUsd;
    }
}
