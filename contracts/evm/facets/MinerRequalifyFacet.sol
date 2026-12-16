// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/DiamondStorage.sol";

/// @notice MinerRegistryFacet.requalifyMiner alone, for a diamond cut before it existed.
contract MinerRequalifyFacet {
    /// Same declaration as MinerRegistryFacet's; nodes clear a disqualification on it.
    event MinerRequalified(uint256 indexed registrationId, address indexed miner, string intent);

    /// Owner only, active registration only, declared intent only; keeps no state.
    function requalifyMiner(uint256 registrationId, string calldata intent) external {
        DiamondStorage.MinerRecord storage r = DiamondStorage.getStorage().minerRecords[registrationId];
        require(r.miner == msg.sender, "MinerRegistryFacet: not the owner");
        require(r.active, "MinerRegistryFacet: registration not active");
        bytes32 want = keccak256(bytes(intent));
        for (uint256 i = 0; i < r.supportedIntents.length; i++) {
            if (keccak256(bytes(r.supportedIntents[i])) == want) {
                emit MinerRequalified(registrationId, msg.sender, intent);
                return;
            }
        }
        revert("MinerRegistryFacet: intent not declared");
    }
}
