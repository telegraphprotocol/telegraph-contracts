// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibPause.sol";
import "./LibDiamond.sol";

/// @title LibSettlementConfigOps
/// @notice The bodies of SettlementFacet's settings: swap router, price source
/// and slippage, the settlement oracle, the emergency pause, and a miner's own
/// payout redirect. A linked library run through delegatecall on the diamond's
/// storage with the caller's msg.sender, so every owner and registrant check
/// sees exactly what it saw in the facet; separate only so the facet deploys in
/// one transaction under EIP-7825. submitEpoch itself stays in the facet.
library LibSettlementConfigOps {
    // Same signatures as SettlementFacet's, so the logs are identical.
    event MinerPayoutAddressSet(bytes32 indexed minerKey, address payout);
    event SettlementOracleSet(address indexed oldOracle, address indexed newOracle);
    event PausedSet(bool paused);

    function setMinerPayoutAddress(bytes32 minerKey, address payout) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        address registrant = ds.minerRecords[uint256(minerKey)].miner;
        require(registrant != address(0) && msg.sender == registrant, "only the miner's registrant");
        ds.minerPayoutAddress[minerKey] = payout;
        emit MinerPayoutAddressSet(minerKey, payout);
    }

    function setSettlementOracle(address oracle) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();
        require(oracle != address(0), "zero address");

        address old = ds.settlementOracle;
        ds.settlementOracle = oracle;
        emit SettlementOracleSet(old, oracle);
    }

    function setPaused(bool paused_) external {
        LibDiamond.enforceIsContractOwner();
        LibPause.layout().paused = paused_;
        emit PausedSet(paused_);
    }
}
