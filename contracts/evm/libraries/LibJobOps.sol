// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibLedger.sol";
import "./LibParams.sol";
import "./LibQuorum.sol";
import "./LibPause.sol";
import "./LibJobRing.sol";
import "./LibMinerIndex.sol";
import "./LibRevenue.sol";
import "./LibProtocolFees.sol";
import "./LibGasRefund.sol";
import "./LibCallbackFee.sol";
import "../interfaces/OnChainData.sol";
import "../interfaces/ISubnetReceiverContract.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title LibJobOps
/// @notice The body of JobFacet.createJob: price the job, take its budget from
/// the agent's wallet, record it. A linked library run through
/// delegatecall on the diamond's storage with the caller's msg.sender (the
/// agent); separate only so the facet deploys in one transaction under EIP-7825.
library LibJobOps {
    using DiamondStorage for DiamondStorage.AppStorage;
    using SafeERC20 for IERC20;

    uint256 internal constant FEE_DENOMINATOR = 10000;

    // Same signature as IERC8183Job's, so the logs are identical. params is
    // the request itself: the node reads it here. It used to decode the
    // transaction's calldata as a createJob call, which is only true when a
    // wallet calls the diamond directly; a dapp contract calling createJob
    // from its own function sent the miner an empty request.
    // miner: the registration a direct call names (createJobForMiner), else 0.
    event JobCreated(
        uint256 indexed jobId,
        address indexed agent,
        bytes32 intentId,
        address callback,
        uint256 miner,
        OnChainData params,
        uint256 budget,
        uint256 fee
    );
    event JobCancelled(uint256 indexed jobId);
    event JobFailed(uint256 indexed jobId, uint8 reason);
    event JobCallbackFailed(uint256 indexed jobId);
    event JobTerminal(uint256 indexed jobId, uint256 fee, uint256 minerPaid);
    event JobOutput(uint256 indexed jobId, bytes32 outputHash, address miner);

    /// Failure reasons in a failJob (the callback gets the words).
    uint8 internal constant FAIL_NO_MINER = 1; // no miner answered
    uint8 internal constant FAIL_BAD_REQUEST = 2; // the params do not fit the intent's inputs
    uint8 internal constant FAIL_NODE = 3; // the node could not process the answer (its own models down)

    /// Tag in the failure message, so it can never be read as a job's answer
    /// (jobMessage) or an epoch's Consensus_Message.
    bytes32 internal constant JOB_FAILURE_TAG = keccak256("TELEGRAPH_JOB_FAILURE_V1");

    /// @notice createJob for the caller, refused if the price is above
    /// maxBudget. The job takes maxBudget (the price alone when it is
    /// type(uint256).max, as createJob passes, or with payNow) from the caller's wallet in this
    /// call (an allowance to the diamond): an escrow balance is a ledger leaf the
    /// chain cannot check until the next root, so it cannot pay a job. Each
    /// miner whose answer the delivered one uses is paid one call at the price
    /// from it, and the rest goes to the agent's ledger (Ahmed, 2026-11-13). miner,
    /// when not 0, is the registration the node tries first; the job is never
    /// refused or failed over it, the node falls back to the intent's ranked
    /// miners.
    function create(
        bytes32 intentId,
        OnChainData calldata params,
        address callback,
        uint256 maxBudget,
        bool payNow,
        uint256 miner
    ) external returns (uint256 jobId) {
        // A paused diamond cannot resolve or fail a job, so it takes none:
        // the agent's only way out would be a cancel after the lock.
        LibPause.whenNotPaused();
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        require(ds.usdcToken != address(0), "USDC not set");
        // Only an intent in the canonical set, by keccak256 of its name. No
        // node serves anything else, so the price sat in a job until the
        // agent cancelled; and an id with no volume of its own (a miner's
        // registration id) was priced at the 1.0x base whatever the intent's
        // demand.
        require(ds.isCanonicalIntentSet[intentId], "not a canonical intent");

        uint256 total = ds.jobBasePrice;
        require(total > 0, "job price not set");

        uint256 volume = ds.intentVolume24h[intentId];
        if (volume > 0 || ds.demandThresholds[0] > 0) {
            uint256 multiplierBps = _getDemandMultiplier(ds, volume);
            uint256 dynamicPrice = (total * multiplierBps) / FEE_DENOMINATOR;
            if (dynamicPrice > total) {
                total = dynamicPrice;
            }
        }
        // The price is set when this runs, and can rise after the agent's
        // quote: a volume update or a base price change (audit D-C07).
        require(total <= maxBudget, "job price above maxBudget");
        // payNow (createJobAndPay): maxBudget is a price cap, the job takes the price and pays one miner.
        uint256 reserve = payNow || maxBudget == type(uint256).max ? total : maxBudget;
        require(reserve <= type(uint64).max, "job budget too large"); // its refund is a ledger deposit

        if (callback != address(0)) {
            uint256 size;
            assembly { size := extcodesize(callback) }
            require(size > 0, "callback has no code");
        }

        // The price comes from the caller and only the caller: never from an
        // address it names, which anyone's allowance would let it drain.
        IERC20(ds.usdcToken).safeTransferFrom(msg.sender, address(this), reserve);
        // Budget is taken but not yet paid out — it is owed to the miner
        // on terminal, or back to the agent on cancel. Tracked so rescueERC20 cannot
        // mistake it for surplus (MF-09).
        ds.totalJobBudget += reserve;

        jobId = ds.jobCounter;
        ds.jobCounter++;

        require(total <= type(uint48).max, "job price too large"); // LibRevenue.QueuedJob
        require(jobId < type(uint48).max, "job ids exhausted");
        DiamondStorage.Job storage j = LibJobRing.at(jobId);
        if (j.ringId != 0 && j.state == DiamondStorage.JobState.Funded) {
            // The job 4,096 earlier still holds the slot. Past its cancel lock
            // it is refunded as its agent's own cancel would, so one job left
            // unresolved cannot stop createJob for everyone; before it, wait.
            require(block.timestamp >= j.createdAt + LibParams.jobCancelDelay(), "job ring full");
            uint256 oldId = uint256(j.ringId) - 1;
            _refund(ds, oldId, j, false);
            LibCallbackFee.settleOut(oldId, j.agent, false, address(0));
            emit JobCancelled(oldId);
        }
        j.agent = msg.sender;
        j.createdAt = uint40(block.timestamp);
        j.ringId = uint48(jobId + 1);
        j.callback = callback;
        j.budget = uint96(reserve);
        j.intentId = intentId;
        // The price of one call, kept only when the job can pay more than one
        // (0 = the budget): a one-call job writes no new slot (LibJobRing.price).
        j.minerPayment = reserve == total ? 0 : uint128(total);
        j.state = DiamondStorage.JobState.Funded; // status bits only once it leaves Funded

        if (callback != address(0)) LibCallbackFee.take(jobId, msg.sender);

        // fee is always 0: kept so the event's signature does not change.
        emit JobCreated(jobId, msg.sender, intentId, callback, miner, params, reserve, 0);
    }

    /// @notice cancelJob for its agent, once the cancel lock has passed:
    /// everything the job took back to the agent's ledger escrow.
    function cancel(uint256 jobId) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        DiamondStorage.Job storage job = LibJobRing.live(jobId);
        require(job.agent == msg.sender, "not job owner");
        require(job.state == DiamondStorage.JobState.Funded, "not fundable");
        require(block.timestamp >= job.createdAt + LibParams.jobCancelDelay(), "job cancel lock");

        _refund(ds, jobId, job, false);
        LibCallbackFee.settleOut(jobId, job.agent, false, address(0));
        emit JobCancelled(jobId);
    }

    /// @notice failJob's body: the quorum's signed word that no miner could
    /// answer the job, or that its request does not fit its intent. The agent is
    /// refunded at once rather than after the cancel lock: in full when no
    /// usable answer was delivered (1, 3), less the 2% fee of one call only
    /// when its request is invalid (2; Ahmed, 2026-11-13). Its callback is
    /// told: ok = false with the reason. The caller (JobFacet) has checked the
    /// sender and the pause.
    function fail(uint256 jobId, uint8 reason, bytes calldata aggSig, uint256 signerBitmap) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        DiamondStorage.Job storage job = LibJobRing.live(jobId);
        require(job.state == DiamondStorage.JobState.Funded, "job not fundable");
        require(reason >= FAIL_NO_MINER && reason <= FAIL_NODE, "unknown failure reason");
        if (!ds.blsBypassJobEnabled) {
            LibQuorum.verify(ds, _failMessage(jobId, reason), aggSig, signerBitmap);
        }
        address agent = job.agent;
        _refund(ds, jobId, job, reason == FAIL_BAD_REQUEST);
        bool ran;
        if (job.callback.code.length > 0) {
            // a wallet or a codeless callback is skipped (JobFacet)
            OnChainData memory none;
            uint256 g = gasleft();
            try ISubnetReceiverContract(job.callback).subnetMessage{gas: LibParams.callbackGas()}(
                jobId, false, none, _failReason(reason)
            ) {
                ran = true;
            } catch {
                emit JobCallbackFailed(jobId);
            }
            LibGasRefund.exclude(g - gasleft()); // the node key pays the callback's gas (N1)
        }
        LibCallbackFee.settleOut(jobId, agent, ran, msg.sender);
        emit JobFailed(jobId, reason);
    }

    /// @notice The message the quorum signs to fail a job: binds the chain,
    /// the frozen set, the job and the reason.
    function failMessage(uint256 jobId, uint8 reason) external view returns (bytes32) {
        return _failMessage(jobId, reason);
    }

    function _failMessage(uint256 jobId, uint8 reason) private view returns (bytes32) {
        return keccak256(
            abi.encode(block.chainid, JOB_FAILURE_TAG, DiamondStorage.getStorage().validatorSetId, jobId, reason)
        );
    }

    function _failReason(uint8 reason) private pure returns (string memory) {
        if (reason == FAIL_NO_MINER) return "no miner answered";
        if (reason == FAIL_BAD_REQUEST) return "the request does not fit the intent's inputs";
        return "the node could not process the answer";
    }

    /// @notice transitionToTerminal's body, for one miner or several (Ahmed,
    /// 2026-11-13: every miner whose answer the delivered one uses is paid).
    /// Each miner is one call charged at its authorised price (Ahmad, 18 Dec
    /// #13: floor x the intent's demand multiplier, the endpoint pricing rules;
    /// an address priced before per-miner pricing has none on record and
    /// settles at the job's quote, which already carries the multiplier), from
    /// what the agent reserved at create — the sum never above maxBudget — and
    /// the rest goes to the agent's ledger as a refund does. miners[0] is the
    /// job's miner (JobOutput). The caller (JobFacet) has checked the sender,
    /// the pause, the quorum and the miners, and calls the agent's callback
    /// after.
    function settle(uint256 jobId, bytes32 outputHash, address[] calldata miners) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        DiamondStorage.Job storage job = LibJobRing.live(jobId);
        uint256 multBps = _getDemandMultiplier(ds, ds.intentVolume24h[job.intentId]);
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
    }

    /// @notice Multi-miner settlement keyed by registrationId so each slot is
    /// always charged its own minPriceUsdc x intent demand multiplier (capped
    /// at quote), never overwritten by another registration on the same wallet.
    function settleByIds(uint256 jobId, bytes32 outputHash, uint256[] calldata minerIds) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        DiamondStorage.Job storage job = LibJobRing.live(jobId);
        uint256 multBps = _getDemandMultiplier(ds, ds.intentVolume24h[job.intentId]);
        uint256 quote = LibJobRing.price(job);
        address[] memory addrs = new address[](minerIds.length);
        uint256[] memory charges = new uint256[](minerIds.length);
        uint256 spent;
        for (uint256 i = 0; i < minerIds.length; i++) {
            DiamondStorage.MinerRecord storage rec = ds.minerRecords[minerIds[i]];
            require(rec.miner != address(0), "unknown miner");
            addrs[i] = rec.miner;
            uint256 raw = rec.minPriceUsdc == 0 ? quote : uint256(rec.minPriceUsdc) * multBps / FEE_DENOMINATOR;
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
    }

    /// The job's budget back to its agent as a ledger deposit: no transfer, so
    /// a USDC-blacklisted agent cannot block failJob. With keepFee (an invalid
    /// request) the 2% of one call goes to the Treasury; a cancel or any other
    /// failure keeps nothing (Umar, 2026-11-05). With no Treasury nothing is kept.
    function _refund(DiamondStorage.AppStorage storage ds, uint256 jobId, DiamondStorage.Job storage job, bool keepFee)
        private
    {
        LibJobRing.setState(jobId, job, DiamondStorage.JobState.Cancelled);
        uint256 budget = job.budget;
        ds.totalJobBudget -= budget;
        if (ds.totalJobBudget == 0) LibGasRefund.noteCleared(1); // the slot's EVM refund
        uint256 fee = keepFee ? invalidRequestFee(ds, job) : 0;
        LibProtocolFees.accrue(fee);
        LibLedger.deposit(job.agent, budget - fee);
    }

    /// What an invalid request keeps: the 2% fee of one call, owed to the
    /// Treasury (none without one). JobFacet.jobFailFee reads it for the node.
    function invalidRequestFee(DiamondStorage.AppStorage storage ds, DiamondStorage.Job storage job)
        internal
        view
        returns (uint256)
    {
        if (ds.treasury == address(0)) return 0;
        uint256 bps = ds.protocolFeeBasisPoints;
        return LibJobRing.price(job) * (bps == 0 ? 200 : bps) / FEE_DENOMINATOR;
    }

    function _getDemandMultiplier(DiamondStorage.AppStorage storage ds, uint256 volume) private view returns (uint256) {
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
