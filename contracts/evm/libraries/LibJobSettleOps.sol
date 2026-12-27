// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibLedger.sol";
import "./LibJobRing.sol";
import "./LibMinerIndex.sol";
import "./LibRevenue.sol";
import "./LibGasRefund.sol";
import "./LibParams.sol";
import "./LibCallbackFee.sol";
import "../interfaces/OnChainData.sol";
import "../interfaces/ISubnetReceiverContract.sol";

/// @title LibJobSettleOps
/// @notice JobFacet's settlement of a job to its miners (transitionToTerminal,
/// resolveJob). A linked library run through delegatecall on the diamond's
/// storage; apart from LibJobOps only so each deploys in one transaction under
/// EIP-7825 (scripts/mainnet/check-deploy-gas.py).
library LibJobSettleOps {
    uint256 internal constant FEE_DENOMINATOR = 10000;

    // Same signatures as IERC8183Job's, so the logs are identical.
    event JobTerminal(uint256 indexed jobId, uint256 fee, uint256 minerPaid);
    event JobOutput(uint256 indexed jobId, bytes32 outputHash, address miner);
    event JobCallbackFailed(uint256 indexed jobId); // JobFacet's

    /// @notice transitionToTerminal's body, for one miner or several (Ahmed,
    /// 2026-11-13: every miner whose answer the delivered one uses is paid).
    /// Each miner is one call charged at its authorised price (Ahmad, 18 Dec
    /// #13: floor x the intent's demand multiplier, the endpoint pricing rules;
    /// an address priced before per-miner pricing has none on record and
    /// settles at the job's quote, which already carries the multiplier), from
    /// what the agent reserved at create — the sum never above maxBudget — and
    /// the rest goes to the agent's ledger as a refund does. miners[0] is the
    /// job's miner (JobOutput). The caller (JobFacet) has checked the sender,
    /// the pause, the quorum and the miners; the agent's callback runs after (_callback).
    function settle(uint256 jobId, bytes32 outputHash, address[] calldata miners, OnChainData calldata response)
        external
    {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        DiamondStorage.Job storage job = LibJobRing.live(jobId);
        (address agent, address callback) = (job.agent, job.callback);
        uint256 multBps = demandMultiplier(ds, ds.intentVolume24h[job.intentId]);
        uint256 quote = LibJobRing.price(job);
        uint256[] memory charges = new uint256[](miners.length);
        uint256 spent;
        for (uint256 i = 0; i < miners.length; i++) {
            uint256 p = LibMinerIndex.layout().priceByAddress[miners[i]];
            uint256 raw = p == 0 ? quote : p * multBps / FEE_DENOMINATOR;
            // Never charge above the job's quoted price (protects against wallet-level price overwrite).
            charges[i] = raw > quote ? quote : raw;
            spent += charges[i];
        }
        require(spent <= job.budget, "over the job's budget");

        LibJobRing.setState(jobId, job, DiamondStorage.JobState.Terminal);
        LibJobRing.layout().outputs[jobId % LibJobRing.SIZE] = outputHash;
        emit JobOutput(jobId, outputHash, miners[0]);
        ds.totalJobBudget -= job.budget;
        if (ds.totalJobBudget == 0) LibGasRefund.noteCleared(1); // the slot's EVM refund
        // A completed job's USDC stays in the diamond and joins the next
        // ledger activation's split (LibRevenue), like every other paid request.
        for (uint256 i = 0; i < miners.length; i++) {
            LibRevenue.queueJob(jobId, miners[i], charges[i]);
        }
        if (job.budget > spent) LibLedger.deposit(job.agent, job.budget - spent);
        // Before the callback: one creating the job 4,096 later would reuse this record's slot.
        emit JobTerminal(jobId, 0, spent);
        _callback(jobId, agent, callback, response);
    }

    /// @notice Multi-miner settlement keyed by registrationId so each slot is
    /// always charged its own minPriceUsdc x intent demand multiplier (capped
    /// at quote), never overwritten by another registration on the same wallet.
    function settleByIds(uint256 jobId, bytes32 outputHash, uint256[] calldata minerIds, OnChainData calldata response)
        external
    {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        DiamondStorage.Job storage job = LibJobRing.live(jobId);
        (address agent, address callback) = (job.agent, job.callback);
        uint256 multBps = demandMultiplier(ds, ds.intentVolume24h[job.intentId]);
        uint256 quote = LibJobRing.price(job);
        address[] memory addrs = new address[](minerIds.length);
        uint256[] memory charges = new uint256[](minerIds.length);
        uint256 spent;
        for (uint256 i = 0; i < minerIds.length; i++) {
            DiamondStorage.MinerRecord storage rec = ds.minerRecords[minerIds[i]];
            require(rec.miner != address(0), "unknown miner");
            addrs[i] = rec.miner;
            uint256 p = rec.minPriceUsdc;
            LibMinerIndex.PriceRaise memory r = LibMinerIndex.layout().raised[minerIds[i]];
            if (r.at >= job.createdAt && r.before < p) p = r.before; // a raise never reaches an open job
            uint256 raw = p == 0 ? quote : p * multBps / FEE_DENOMINATOR;
            charges[i] = raw > quote ? quote : raw;
            spent += charges[i];
        }
        require(spent <= job.budget, "over the job's budget");

        LibJobRing.setState(jobId, job, DiamondStorage.JobState.Terminal);
        LibJobRing.layout().outputs[jobId % LibJobRing.SIZE] = outputHash;
        emit JobOutput(jobId, outputHash, addrs[0]);
        ds.totalJobBudget -= job.budget;
        if (ds.totalJobBudget == 0) LibGasRefund.noteCleared(1);
        for (uint256 i = 0; i < addrs.length; i++) {
            LibRevenue.queueJob(jobId, addrs[i], charges[i]);
        }
        if (job.budget > spent) LibLedger.deposit(job.agent, job.budget - spent);
        emit JobTerminal(jobId, 0, spent);
        _callback(jobId, agent, callback, response);
    }

    /// The agent's callback. It gets a fixed stipend, never the rest of the
    /// transaction: one that burned everything left too little to finish, so the
    /// resolution reverted for good, every retry cost the node key its gas, and the
    /// agent could cancel with the answer already public. A callback needing more
    /// simply fails here. An address with no code (a wallet, or a callback whose
    /// code is gone) is skipped: Solidity checks the code outside the try, so the
    /// whole resolution reverted.
    function _callback(uint256 jobId, address agent, address callback, OnChainData calldata response) private {
        bool ran;
        if (callback.code.length > 0) {
            uint256 g = gasleft();
            try ISubnetReceiverContract(callback).subnetMessage{gas: LibParams.callbackGas()}(
                jobId, true, response, ""
            ) {
                ran = true;
            } catch {
                emit JobCallbackFailed(jobId);
            }
            LibGasRefund.exclude(g - gasleft()); // the node key pays the callback's gas (N1)
        }
        LibCallbackFee.settleOut(jobId, agent, ran, msg.sender);
    }

    function demandMultiplier(DiamondStorage.AppStorage storage ds, uint256 volume) internal view returns (uint256) {
        uint256[4] storage thresholds = ds.demandThresholds;
        uint256[4] storage multipliers = ds.demandMultipliers;

        if (thresholds[0] == 0 && multipliers[0] == 0) {
            return FEE_DENOMINATOR; // 1.0x if not initialized
        }

        for (uint256 i = 3; i > 0; i--) {
            if (volume >= thresholds[i]) {
                return multipliers[i];
            }
        }
        if (volume >= thresholds[0]) {
            return multipliers[0];
        }
        return FEE_DENOMINATOR; // 1.0x base rate
    }
}
