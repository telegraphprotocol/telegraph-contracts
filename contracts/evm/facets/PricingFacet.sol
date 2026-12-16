// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/LibDiamond.sol";
import "../libraries/DiamondStorage.sol";
import "../libraries/LibGasRefund.sol";
import "../libraries/LibBounds.sol";

contract PricingFacet {
    using DiamondStorage for DiamondStorage.AppStorage;

    uint256 internal constant BPS_BASE = 10000; // 1.0x in basis points

    event DemandTiersUpdated(uint256[4] thresholds, uint256[4] multipliers);
    event IntentVolumeUpdated(bytes32 indexed intentId, uint256 volume);
    event VolumeOracleUpdated(address indexed oracle);

    function setDemandTiers(
        uint256[4] calldata thresholds,
        uint256[4] calldata multipliers
    ) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();

        (uint256 maxMultiplier,,,) = LibBounds.get();
        for (uint256 i = 0; i < 4; i++) {
            require(multipliers[i] >= BPS_BASE, "multiplier below 1x");
            require(multipliers[i] <= maxMultiplier, "multiplier above the bound");
            if (i > 0) {
                require(thresholds[i] > thresholds[i - 1], "thresholds not ascending");
            }
        }

        ds.demandThresholds = thresholds;
        ds.demandMultipliers = multipliers;

        emit DemandTiersUpdated(thresholds, multipliers);
    }

    function getDemandMultiplier(uint256 volume24h) public view returns (uint256 multiplierBps) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();

        uint256[4] storage thresholds = ds.demandThresholds;
        uint256[4] storage multipliers = ds.demandMultipliers;

        if (thresholds[0] == 0 && multipliers[0] == 0) {
            return BPS_BASE;
        }

        for (uint256 i = 3; i > 0; i--) {
            if (volume24h >= thresholds[i]) {
                return multipliers[i];
            }
        }
        if (volume24h >= thresholds[0]) {
            return multipliers[0];
        }
        return BPS_BASE;
    }

    function getSignalPrice(
        uint256 minPriceUsdc,
        uint256 volume24h
    ) external view returns (uint256 signalPrice) {
        uint256 multiplierBps = getDemandMultiplier(volume24h);
        return (minPriceUsdc * multiplierBps) / BPS_BASE;
    }

    function getDemandTiers() external view returns (
        uint256[4] memory thresholds,
        uint256[4] memory multipliers
    ) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        return (ds.demandThresholds, ds.demandMultipliers);
    }

    /// @notice Set the address permitted to push intent volumes (the Node).
    /// @dev Owner only; the volumeOracle itself is then free to call
    /// setIntentVolumes repeatedly without the owner.
    function setVolumeOracle(address oracle) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();
        require(oracle != address(0), "zero oracle");

        ds.volumeOracle = oracle;

        emit VolumeOracleUpdated(oracle);
    }

    function volumeOracle() external view returns (address) {
        return DiamondStorage.getStorage().volumeOracle;
    }

    /// Transient: the intents the running setIntentVolumes call has written.
    bytes32 private constant VOLUME_SEEN = keccak256("telegraph.pricing.volume-seen");

    /// @notice Push rolling 24h request volumes per intent (demand-based pricing).
    /// @dev Gated on the dedicated volumeOracle so the Node can call it every epoch
    /// without the owner.
    /// Each intent at most once a call: a volume written and put back in the
    /// same call is gas the EVM hands back (EIP-2200), which the pool would pay
    /// again.
    function setIntentVolumes(
        bytes32[] calldata intentIds,
        uint256[] calldata volumes
    ) external {
        uint256 startGas = gasleft();
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        require(msg.sender == ds.volumeOracle, "not volume oracle");
        require(intentIds.length == volumes.length, "array length mismatch");

        uint256 cleared;
        for (uint256 i = 0; i < intentIds.length; i++) {
            bytes32 seen = keccak256(abi.encode(VOLUME_SEEN, intentIds[i]));
            bool repeated;
            assembly ("memory-safe") {
                repeated := tload(seen)
                tstore(seen, 1)
            }
            require(!repeated, "repeated intent id");
            if (volumes[i] == 0 && ds.intentVolume24h[intentIds[i]] != 0) cleared++;
            ds.intentVolume24h[intentIds[i]] = volumes[i];
            emit IntentVolumeUpdated(intentIds[i], volumes[i]);
        }
        // The marks last the whole transaction: clear them for a later call.
        for (uint256 i = 0; i < intentIds.length; i++) {
            bytes32 seen = keccak256(abi.encode(VOLUME_SEEN, intentIds[i]));
            assembly ("memory-safe") {
                tstore(seen, 0)
            }
        }
        LibGasRefund.noteCleared(cleared);
        // The node key's gas, from the Gas Subsidy Pool (only when the volume
        // oracle is the node key: LibGasRefund pays the settlement key alone).
        LibGasRefund.refund(startGas);
    }

    function getIntentVolume(bytes32 intentId) external view returns (uint256) {
        return DiamondStorage.getStorage().intentVolume24h[intentId];
    }

    /// @notice Demand multiplier (bps) currently in effect for an intent, derived
    /// from its stored 24h volume. This is the single authoritative source for
    /// off-chain pricing (x402, WS signals) so every path charges the same
    /// floor × multiplier the on-chain job path (createJob) applies.
    function getIntentMultiplier(bytes32 intentId) external view returns (uint256) {
        return getDemandMultiplier(DiamondStorage.getStorage().intentVolume24h[intentId]);
    }

    /// @notice Demand-adjusted signal price for an intent: floor × multiplier.
    /// @param intentId  the intent whose stored 24h volume selects the multiplier
    /// @param minPriceUsdc  the miner's floor price (μUSDC)
    function getIntentSignalPrice(bytes32 intentId, uint256 minPriceUsdc) external view returns (uint256) {
        uint256 multiplierBps = getDemandMultiplier(DiamondStorage.getStorage().intentVolume24h[intentId]);
        return (minPriceUsdc * multiplierBps) / BPS_BASE;
    }
}