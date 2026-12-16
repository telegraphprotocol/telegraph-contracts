// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/DiamondStorage.sol";
import "../libraries/LibDiamond.sol";

contract RewardFacet {
    using DiamondStorage for DiamondStorage.AppStorage;

    event RewardPoolFunded(address indexed funder, uint256 amount, uint256 newPoolBalance);

    function claimReward() external view returns (uint256) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        require(ds.isValidSigner[msg.sender], "Caller must be a valid signer");
        return getUnclaimedRewards(msg.sender);
    }

    function getUnclaimedRewards(address _signer) public view returns (uint256) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        uint256 newRewardsPerShare = ds.rewardsPerShare - ds.lastRewardsPerShare[_signer];
        return newRewardsPerShare;
    }

    function updateTokenReward() external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        if (block.timestamp - ds.lastHalvingTime > 182 days) {
            ds.halvingHistory[ds.totalClaimIntervals].interval = ds.totalClaimIntervals + 1;
            ds.halvingHistory[ds.totalClaimIntervals].halvingAmount = ds.transactionReward;
            ds.lastHalvingTime = block.timestamp;
            ds.transactionReward = ds.transactionReward / 2;
        }
    }

    function updateRewardsPerShare(uint256 amount) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        uint256 totalSigners = ds.signersArr.length;
        require(totalSigners > 0, "No signers available");
        uint256 newRewardPerShare = amount / totalSigners;
        ds.rewardsPerShare = ds.rewardsPerShare + newRewardPerShare;
    }

    function fundRewardPool(uint256 amount) external {
        LibDiamond.enforceIsContractOwner();
    }
}