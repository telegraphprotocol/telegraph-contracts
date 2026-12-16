// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/DiamondStorage.sol";
import "../libraries/LibDiamond.sol";

contract WebSocketFacet {
    using DiamondStorage for DiamondStorage.AppStorage;

    event WalletBlacklisted(address indexed user);
    event WalletUnblacklisted(address indexed user);

    // recordDelivery (an unchecked legacy write the node never called) is gone;
    // deliveryProcessed and userDelivered stay in AppStorage, unused.

    function blacklistWallet(address user) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();

        ds.blacklisted[user] = true;
        emit WalletBlacklisted(user);
    }

    /// The undo of blacklistWallet (Talha 11-04 #12).
    function unblacklistWallet(address user) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();

        ds.blacklisted[user] = false;
        emit WalletUnblacklisted(user);
    }

    function isBlacklisted(address user) external view returns (bool) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        return ds.blacklisted[user];
    }
}
