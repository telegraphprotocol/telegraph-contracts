// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibMinerBond.sol";
import "./LibDiamond.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title LibMinerBondOps
/// @notice MinerRegistryFacet's bond operations: move a registration's bond
/// (LibMinerRegistryOps calls this), withdraw released USDC, set the bond
/// parameters, quote a bond, read a registration's bond. A linked
/// library run through delegatecall on the diamond's storage with the caller's
/// msg.sender; separate only so every piece deploys in one transaction under
/// EIP-7825. See LibMinerBond for the bond rules.
library LibMinerBondOps {
    using SafeERC20 for IERC20;

    // Same signatures as MinerRegistryFacet's, so the logs are identical.
    event MinerBondWithdrawn(address indexed miner, uint256 usdc);
    event MinerBondParamsSet(LibMinerBond.Params params);
    event MinerBondSet(uint256 indexed registrationId, address indexed miner, uint256 usd, uint256 usdc);
    event MinerBondReleased(address indexed miner, uint256 usdc, uint64 unlockAt);

    /// @notice Withdraw the USDC released to the caller.
    function withdraw() external returns (uint256 amount) {
        LibMinerBond.Layout storage b = LibMinerBond.layout();
        uint256 held = b.released[msg.sender];
        amount = b.unlocked[msg.sender];
        if (held != 0 && block.timestamp >= b.unlockAt[msg.sender]) {
            amount += held;
            b.released[msg.sender] = 0;
        }
        require(amount > 0, held > 0 ? "bond still locked" : "no released bond");
        b.unlocked[msg.sender] = 0;
        b.total -= amount;
        IERC20(DiamondStorage.getStorage().usdcToken).safeTransfer(msg.sender, amount);
        emit MinerBondWithdrawn(msg.sender, amount);
    }

    /// @notice Set the bond parameters. A miner's whole bond is repriced at
    /// them the next time it adds or replaces a registration; ending one only
    /// ever releases.
    function setParams(LibMinerBond.Params memory p) external {
        LibDiamond.enforceIsContractOwner();
        require(p.fullPriceIntents >= 1, "fullPriceIntents below 1");
        require(p.releaseDelay <= 30 days, "releaseDelay above 30 days");
        LibMinerBond.layout().params = p;
        emit MinerBondParamsSet(p);
    }

    /// @notice The bond for `intentCount` unique intents now.
    function quote(uint256 intentCount) external view returns (uint256 usd, uint256 usdc) {
        usd = LibMinerBond.usdFor(LibMinerBond.layout().params, intentCount);
        usdc = usd;
    }

    /// @notice minerBond: the bond behind a registration (see the facet).
    function bondOf(uint256 registrationId) external view returns (uint256 usd, uint256 usdc) {
        LibMinerBond.Layout storage b = LibMinerBond.layout();
        if (b.usd[registrationId] != 0 || b.usdc[registrationId] != 0) {
            return (b.usd[registrationId], b.usdc[registrationId]);
        }
        if (b.countedIntents[registrationId] == 0) return (0, 0);
        address miner = DiamondStorage.getStorage().minerRecords[registrationId].miner;
        return (b.minerUsd[miner], b.minerUsdc[miner]);
    }

    /// @dev Registration `fromId` (0: none) of `miner` gives way to `toId`
    /// (0: none), which declares `n` unique intents, and the miner's one bond
    /// is brought to the bond for its new total of intents (LibMinerBond):
    /// a shortfall is paid in USDC by `payer` (the miner itself, or the admin
    /// for a migration import; the bond is the miner's either way), a surplus is
    /// released pro rata to the miner. The bond is repriced at the parameters in
    /// force whenever the miner adds or replaces a registration; ending one
    /// never costs anything, even after a price rise.
    function rebond(address miner, address payer, uint256 fromId, uint256 toId, uint256 n) external {
        LibMinerBond.Layout storage b = LibMinerBond.layout();
        uint256 have = b.minerUsd[miner];
        uint256 held = b.minerUsdc[miner];
        // A bond posted per registration before the per-miner bond joins it;
        // its intents were never counted, so its surplus is released below.
        if (b.usd[fromId] != 0 || b.usdc[fromId] != 0) {
            have += b.usd[fromId];
            held += b.usdc[fromId];
            delete b.usd[fromId];
            delete b.usdc[fromId];
        }
        uint256 intents = b.minerIntents[miner] - b.countedIntents[fromId] + n;
        delete b.countedIntents[fromId];
        if (toId != 0) b.countedIntents[toId] = n;
        b.minerIntents[miner] = intents;

        uint256 want = intents == 0 ? 0 : LibMinerBond.usdFor(b.params, intents);
        if (want > have) {
            if (toId == 0) want = have; // ending a registration never costs anything
            else held += LibMinerBond.post(b, payer, want - have);
        } else if (want < have) {
            uint256 out = (held * (have - want)) / have;
            held -= out;
            emit MinerBondReleased(miner, out, LibMinerBond.release(b, miner, out));
        }
        b.minerUsd[miner] = want;
        b.minerUsdc[miner] = held;
        emit MinerBondSet(toId != 0 ? toId : fromId, miner, want, held);
    }
}
