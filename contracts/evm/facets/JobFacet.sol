// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/LibBounds.sol";
import "../libraries/LibParams.sol";
import "../libraries/LibJobRing.sol";
import "../libraries/LibJobOps.sol";
import "../libraries/DiamondStorage.sol";
import "../libraries/LibRevenue.sol";
import "../libraries/LibProtocolFees.sol";
import "../libraries/LibPause.sol";
import "../libraries/LibGasRefund.sol";
import "../libraries/LibCallbackFee.sol";
import "../libraries/LibQuorum.sol";
import "../libraries/LibDiamond.sol";
import "../interfaces/IERC8183Job.sol";
import "../interfaces/ISubnetReceiverContract.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract JobFacet is IERC8183Job {
    using DiamondStorage for DiamondStorage.AppStorage;

    uint256 internal constant FEE_DENOMINATOR = 10000;

    event JobBasePriceSet(uint256 price);
    /// The job's callback reverted or ran out of its stipend: the agent was not told.
    event JobCallbackFailed(uint256 indexed jobId);

    /// @notice Every create takes its budget from the caller's wallet in the
    /// call (an allowance to the diamond): the price (createJob,
    /// createJobAndPay), or maxBudget (createJobCapped, createJobForMiner
    /// without payNow), from which each miner whose answer is used is paid
    /// one call and the rest goes to the caller's ledger. A cancel or fail
    /// refunds into the caller's ledger escrow (LibJobOps).
    function createJob(
        bytes32 intentId,
        OnChainData calldata params,
        address callback
    ) external returns (uint256 jobId) {
        jobId = LibJobOps.create(intentId, params, callback, type(uint256).max, false, 0);
    }

    /// @notice createJob, refused if its price is above maxBudget, reserving
    /// maxBudget so that several miners can be paid. The price is set when the
    /// transaction runs (base price times the intent's demand multiplier), and
    /// can rise between an agent's quote and inclusion.
    function createJobCapped(
        bytes32 intentId,
        OnChainData calldata params,
        address callback,
        uint256 maxBudget
    ) external returns (uint256 jobId) {
        jobId = LibJobOps.create(intentId, params, callback, maxBudget, false, 0);
    }

    /// @notice A price cap, not a reserve: the job takes the price alone from
    /// the caller's USDC (an allowance to the diamond) and pays one miner.
    /// Cancelled, it refunds into the caller's ledger escrow, like any job.
    function createJobAndPay(
        bytes32 intentId,
        OnChainData calldata params,
        address callback,
        uint256 maxBudget
    ) external returns (uint256 jobId) {
        jobId = LibJobOps.create(intentId, params, callback, maxBudget, true, 0);
    }

    /// @notice A direct call: createJobAndPay with payNow, createJobCapped
    /// without, but the node tries miner registration `miner` first. Priced
    /// and answered by the intent like any job, and never failed over the
    /// choice: a miner that does not serve the intent, or does not answer,
    /// gives way to the intent's ranked miners.
    function createJobForMiner(
        bytes32 intentId,
        uint256 miner,
        OnChainData calldata params,
        address callback,
        uint256 maxBudget,
        bool payNow
    ) external returns (uint256 jobId) {
        jobId = LibJobOps.create(intentId, params, callback, maxBudget, payNow, miner);
    }

    // LibParams.jobCancelDelay: how long a funded job cannot be cancelled,
    // the node's window to resolve it. The answer is public calldata the
    // moment the node sends it, so without this an agent could cancel ahead of
    // it (audit F-02). LibParams.jobCallbackGas: gas the agent's job callback
    // may use (up to 2M; LibParams.callbackGas refuses a transaction that
    // could not give it all). The node sizes a resolution from its gas
    // estimate (settlement.ResolveJobs). The Gas Subsidy Pool refunds it, so it
    // bounds what one job's callback costs.

    /// @notice After the cancel lock, refunds everything the job took into the
    /// agent's ledger escrow (LibJobOps.cancel).
    function cancelJob(uint256 jobId) external {
        LibJobOps.cancel(jobId);
    }

    /// Tag in the job message, so it can never be read as an epoch's
    /// Consensus_Message (whose second word is PROTOCOL_VERSION).
    bytes32 internal constant JOB_MESSAGE_TAG = keccak256("TELEGRAPH_JOB_RESOLUTION_V1");

    /// @param aggSig       BLS aggregate over the job message (jobMessage) by
    ///                     the validators in signerBitmap
    /// @param signerBitmap bit i = the frozen active set's i-th validator, as
    ///                     in submitEpoch
    /// @param response     the answer the agent's callback receives; the
    ///                     quorum signs its hash, so the sender cannot change it
    function transitionToTerminal(
        uint256 jobId,
        bytes32 outputHash,
        address miner,
        bytes calldata aggSig,
        uint256 signerBitmap,
        OnChainData calldata response
    ) external {
        uint256 startGas = gasleft();
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();

        // Audit 2026-08-03 (MF-11): this function had NO caller check at all. It pays
        // `job.minerPayment` to the `miner` address supplied in calldata, and the BLS
        // branch below is skipped whenever `blsPublicKey[0] == 0` — which is every
        // deployment, because the BLS layer is non-functional on both sides (C-03).
        // Anyone could therefore resolve any Funded job, name themselves as the miner,
        // and collect the payment. Same class of hole as C-01, on the job rail.
        //
        // Gated on the same settlement authority as submitEpoch: job resolution is a
        // settlement action, and under a multi-validator set it moves with the elected
        // block builder rather than needing its own separate authority.
        _enforceCanResolveJob(ds);
        LibPause.whenNotPaused();

        DiamondStorage.Job storage job = LibJobRing.live(jobId); // "no such job" if never created or recycled
        require(job.state == DiamondStorage.JobState.Funded, "job not fundable");
        require(miner != address(0), "zero miner");

        // The same quorum as submitEpoch (whitepaper v2 §8.7): tau of the
        // frozen active set sign the resolution, so the node that sends it
        // can change none of it. At |V| = 1, tau is 1 and the node signs
        // alone. Verification is unconditional unless the owner turned the
        // job bypass on: an empty signature is never a skip (C-02).
        if (!ds.blsBypassJobEnabled) {
            LibQuorum.verify(ds, jobMessage(jobId, outputHash, miner, response), aggSig, signerBitmap);
        }

        address[] memory one = new address[](1);
        one[0] = miner;
        _settle(jobId, job.callback, outputHash, one, response);
        LibGasRefund.refund(startGas); // the node key's gas, from the Gas Subsidy Pool
    }

    /// LibJobOps.settle, then the agent's callback. It gets a fixed stipend,
    /// never the rest of the transaction: one that burned everything left too
    /// little to finish, so the resolution reverted for good, every retry cost
    /// the node key its gas, and the agent could cancel with the answer already
    /// public. A callback needing more simply fails here. An address with no
    /// code (a wallet, or a callback whose code is gone) is skipped: Solidity
    /// checks the code outside the try, so the whole resolution reverted.
    function _settle(
        uint256 jobId,
        address callback,
        bytes32 outputHash,
        address[] memory miners,
        OnChainData calldata response
    ) internal {
        // Read before settle/callback: a callback creating the job 4,096 later reuses this slot.
        address agent = LibJobRing.at(jobId).agent;
        LibJobOps.settle(jobId, outputHash, miners);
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

    /// @notice transitionToTerminal paying every miner registration whose answer
    /// the delivered one uses (each at its own registration's minPriceUsdc x
    /// intent demand multiplier, capped at quote, from maxBudget; rest released
    /// to agent's ledger). minerIds[0] is the job's miner; a registration id is
    /// paid at most once per job ("duplicate miner"). The quorum signs
    /// resolveJobMessage (V3 tag), binding the exact registration ids.
    function resolveJob(
        uint256 jobId,
        bytes32 outputHash,
        uint256[] calldata minerIds,
        bytes calldata aggSig,
        uint256 signerBitmap,
        OnChainData calldata response
    ) external {
        uint256 startGas = gasleft();
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        _enforceCanResolveJob(ds);
        LibPause.whenNotPaused();
        DiamondStorage.Job storage job = LibJobRing.live(jobId);
        require(job.state == DiamondStorage.JobState.Funded, "job not fundable");
        if (!ds.blsBypassJobEnabled) {
            LibQuorum.verify(ds, resolveJobMessage(jobId, outputHash, minerIds, response), aggSig, signerBitmap);
        }
        require(minerIds.length > 0, "zero miner");
        for (uint256 i = 0; i < minerIds.length; i++) {
            require(minerIds[i] != 0, "zero miner");
            for (uint256 k = 0; k < i; k++) {
                require(minerIds[k] != minerIds[i], "duplicate miner");
            }
        }
        address agent = job.agent;
        LibJobOps.settleByIds(jobId, outputHash, minerIds);
        bool ran;
        if (job.callback.code.length > 0) {
            uint256 g = gasleft();
            try ISubnetReceiverContract(job.callback).subnetMessage{gas: LibParams.callbackGas()}(
                jobId, true, response, ""
            ) {
                ran = true;
            } catch {
                emit JobCallbackFailed(jobId);
            }
            LibGasRefund.exclude(g - gasleft());
        }
        LibCallbackFee.settleOut(jobId, agent, ran, msg.sender);
        LibGasRefund.refund(startGas);
    }

    /// Tag of resolveJob's message (V3 = registration ids): never read as jobMessage's, V2, or an epoch's.
    bytes32 internal constant JOB_PAID_TAG = keccak256("TELEGRAPH_JOB_RESOLUTION_V3");

    /// @notice The message the quorum signs for resolveJob: binds chain, V3 tag,
    /// validator set, job, outputHash, registration ids, and callback response.
    function resolveJobMessage(
        uint256 jobId,
        bytes32 outputHash,
        uint256[] calldata minerIds,
        OnChainData calldata response
    ) public view returns (bytes32) {
        return keccak256(
            abi.encode(
                block.chainid,
                JOB_PAID_TAG,
                DiamondStorage.getStorage().validatorSetId,
                jobId,
                outputHash,
                keccak256(abi.encode(minerIds)),
                keccak256(abi.encode(response))
            )
        );
    }

    /// @notice The quorum's signed word that no miner could answer a job (or
    /// that its request does not fit its intent): the agent is refunded at
    /// once into its ledger, in full unless the request is invalid (reason 2:
    /// less the 2% fee of one call), and its callback gets ok = false with the
    /// reason (LibJobOps.fail). Same sender and quorum as transitionToTerminal; the
    /// sender's gas is refunded from the Gas Subsidy Pool.
    /// @param reason 1 = no miner answered, 2 = the request does not fit the
    ///               intent's inputs, 3 = the node could not process the answer
    function failJob(uint256 jobId, uint8 reason, bytes calldata aggSig, uint256 signerBitmap) external {
        uint256 startGas = gasleft();
        _enforceCanResolveJob(DiamondStorage.getStorage());
        LibPause.whenNotPaused();
        LibJobOps.fail(jobId, reason, aggSig, signerBitmap);
        LibGasRefund.refund(startGas);
    }

    /// @notice What failJob(jobId, reason) keeps of a Funded job: the 2% fee of
    /// one call for an invalid request (2), nothing for any other reason. The
    /// node logs it before it sends failJob (jobs here record no fee in getJob).
    function jobFailFee(uint256 jobId, uint8 reason) external view returns (uint256) {
        DiamondStorage.Job storage job = LibJobRing.live(jobId);
        require(job.state == DiamondStorage.JobState.Funded, "job not fundable");
        return reason == LibJobOps.FAIL_BAD_REQUEST ? LibJobOps.invalidRequestFee(DiamondStorage.getStorage(), job) : 0;
    }

    /// @notice The message the quorum signs to fail a job (LibJobOps.failMessage).
    function jobFailMessage(uint256 jobId, uint8 reason) external view returns (bytes32) {
        return LibJobOps.failMessage(jobId, reason);
    }

    /// @notice The message the validator quorum signs to resolve a job. The
    /// node reads it here rather than rebuilding it, so it signs exactly the
    /// bytes this facet checks. block.chainid stands on its own (the set id is
    /// stored, so a chain split would copy it); validatorSetId binds this
    /// diamond and the frozen set; the response hash binds the callback data.
    function jobMessage(uint256 jobId, bytes32 outputHash, address miner, OnChainData calldata response)
        public
        view
        returns (bytes32)
    {
        return keccak256(
            abi.encode(
                block.chainid,
                JOB_MESSAGE_TAG,
                DiamondStorage.getStorage().validatorSetId,
                jobId,
                outputHash,
                miner,
                keccak256(abi.encode(response))
            )
        );
    }

    /// @dev Mirrors SettlementFacet._enforceCanSubmitEpoch. Kept as a separate copy
    /// rather than shared, because facets cannot call each other's internals and
    /// duplicating six lines is cheaper than another library import in the diamond's
    /// constructor gas budget (M-10). Any change here must be mirrored there.
    function _enforceCanResolveJob(DiamondStorage.AppStorage storage ds) internal view {
        address oracle = ds.settlementOracle != address(0) ? ds.settlementOracle : ds.volumeOracle;
        require(oracle != address(0) && msg.sender == oracle, "not authorized to resolve job");
    }

    function setJobBasePrice(uint256 price) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();
        (,, uint256 bound,) = LibBounds.get();
        require(price <= bound, "job price above the bound");
        ds.jobBasePrice = price;
        emit JobBasePriceSet(price);
    }

    /// @notice Flat USDC fee escrowed per job with a callback (default 0 = off, max 1 USDC).
    function setCallbackFee(uint256 amount) external {
        LibDiamond.enforceIsContractOwner();
        LibCallbackFee.setFee(amount);
    }

    function callbackFee() external view returns (uint256) {
        return LibCallbackFee.fee();
    }

    function callbackFeeOf(uint256 jobId) external view returns (uint256) {
        return LibCallbackFee.feeOf(jobId);
    }

    /// @notice A job's record while it is in LibJobRing; once its slot holds a
    /// later job, only its state (Terminal or Cancelled), the rest being in
    /// JobCreated / JobOutput. A job never created reads all zeros.
    function getJob(uint256 jobId) external view returns (Job memory) {
        (DiamondStorage.Job storage j, bool live) = LibJobRing.peek(jobId);
        if (!live) {
            Job memory old;
            uint256 st = LibJobRing.statusOf(jobId);
            if (st == 2) old.state = IERC8183Job.State.Terminal;
            else if (st == 3) old.state = IERC8183Job.State.Cancelled;
            return old;
        }
        return Job({
            agent: j.agent,
            intentId: j.intentId,
            callback: j.callback,
            budget: j.budget,
            minerPayment: LibJobRing.price(j), // the base quote; each payee settles at its own price (Ahmad, 18 Dec #13)
            protocolFee: 0,
            state: j.state == DiamondStorage.JobState.Funded
                ? IERC8183Job.State.Funded
                : j.state == DiamondStorage.JobState.Terminal
                    ? IERC8183Job.State.Terminal
                    : IERC8183Job.State.Cancelled,
            createdAt: j.createdAt
        });
    }

    /// @notice The answer's hash while the job is in LibJobRing and answered
    /// (a reused slot holds the previous job's until then); afterwards in its
    /// JobOutput event.
    function getJobOutput(uint256 jobId) external view returns (bytes32) {
        (DiamondStorage.Job storage j, bool live) = LibJobRing.peek(jobId);
        return live && j.state == DiamondStorage.JobState.Terminal
            ? LibJobRing.layout().outputs[jobId % LibJobRing.SIZE]
            : bytes32(0);
    }

    /// @notice No longer kept on chain (a new storage slot per job): an agent's
    /// jobs are its JobCreated events, filtered on the indexed agent.
    function jobsByAgent(address) external pure returns (uint256[] memory) {
        revert("jobsByAgent: read JobCreated events (agent is indexed)");
    }

    /// @notice The ring's size (LibJobRing): a diamond answering this keeps its
    /// job records there, so the upgrade scripts may swap this facet safely.
    function jobRingSize() external pure returns (uint256) {
        return LibJobRing.SIZE;
    }

    function jobCount() external view returns (uint256) {
        return DiamondStorage.getStorage().jobCounter;
    }

    /// @notice USDC currently committed to Funded jobs.
    ///
    /// One term of LibEscrow.usdcObligations (TreasuryFacet.obligations), which
    /// rescueERC20 bases "surplus" on.
    function totalJobBudget() external view returns (uint256) {
        return DiamondStorage.getStorage().totalJobBudget;
    }

    function getJobBasePrice() external view returns (uint256) {
        return DiamondStorage.getStorage().jobBasePrice;
    }
}