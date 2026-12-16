// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

library DiamondStorage {
    bytes32 constant DIAMOND_STORAGE_POSITION = keccak256("diamond.telegraph.port.storage");

    struct Signer {
        string domain;
        string moniker;
        uint256 signerTime;
    }

    struct HalvingIntervals {
        uint256 interval;
        uint256 halvingAmount;
    }

    struct OutboundTransactions {
        address sender;
        uint256 feeAmount;
        address destination;
        string chain;
        string preferredNode;
        string OPCode;
    }

    struct InboundTransactions {
        uint256 amount;
        address sender;
        address destination;
        string chain;
    }

    struct SubnetRequest {
        address sender;
        uint256 subnetId;
        string endpoint;
        address callbackContract;
        uint256 timestamp;
        bool processed;
    }

    /// Six slots: active packs with miner, minPriceUsdc with feeAddress
    /// (each new slot is ~111k gas on Glamsterdam; the miner import pays it).
    struct MinerRecord {
        address miner;
        bool active;
        string yamlUrl;
        bytes32 yamlHash;
        bytes32 intentId;
        address feeAddress;
        uint96 minPriceUsdc;
        string[] supportedIntents;
    }

    struct CollectorRecord {
        address collector;
        bytes32 intentId;
        string yamlUrl;
        bytes32 yamlHash;
        address feeAddress;
        bool active;
        address approvedBy;
    }

    struct WasmRecord {
        address author;
        bytes32 intentId;
        bytes32 wasmHash;
        string wasmUrl;
        // Canonical intent name, e.g. "CHAT_COMPLETION".
        //
        // Replaced `string[] whitelistedUrls` IN PLACE: both occupy exactly one
        // slot, so `active` and `bondAmount` keep their offsets and nothing
        // after this shifts. Keep it that way — see the storage-collision
        // warning in the Collector Registry section below.
        string intent;
        bool active;
        uint256 bondAmount;
        // Machina payout address for this scoring module's author — the WASM
        // equivalent of MinerRecord.feeAddress and CollectorRecord.feeAddress,
        // which both had one from the start while this record had none, leaving
        // nowhere to send a WASM author's earnings but the registering EOA.
        //
        // APPENDED at the end of the struct, deliberately. wasmRecords is a
        // mapping, so each record starts at its own keccak(key, slot) and runs
        // forward into slots nothing else claims: adding a trailing field moves
        // no existing field's offset. Records written before this upgrade read
        // back address(0) here, which getWasm reports honestly rather than
        // pretending — see the zero-address note on registerWasm.
        //
        // Do NOT insert a field above this line; see the storage-collision
        // warning in the Collector Registry section below.
        address feeAddress;
        // Hosted, runnable execution endpoint for this WASM module — lets the
        // node evaluate a candidate remotely before downloading its binary
        // (a later phase, not yet implemented; this field is plumbing only).
        // APPENDED at the end, same safety rationale as feeAddress above:
        // wasmRecords is a mapping, so this claims no other field's slot.
        // Records written before this upgrade read back "".
        string wasmRunnableUrl;
    }

    enum EntityType {
        MINER,
        COLLECTOR,
        WASM_AUTHOR
    }

    /// Lives only in `pendingWithdrawals`, a mapping, so fields may be appended.
    struct Withdrawal {
        uint256 amount;
        /// The latest it unlocks: the time fallback (EscrowFacet).
        uint256 unlockTime;
        /// The State_Sequence that unlocks it, two blocks past the request.
        /// 0 on a request made before this field existed: time only.
        uint256 unlockSequence;
    }

    // Dedicated struct for validator unbonding (TEL-40), NOT a reuse of
    // Withdrawal above. Escrow withdrawals (agent USDC, unlocked by settled
    // blocks, see EscrowFacet) and validator unbonding (manager Machina stake, 21-day
    // timelock, see ValidatorRegistryFacet) are unrelated domains that
    // happen to share a shape. Keeping them as separate types means a
    // future field added to one (e.g. a reason code) can never leak into
    // the other.
    struct UnbondRequest {
        uint256 amount;
        uint256 unlockTime;
    }

    /// Append only, at most LibJobRing.MAX_STATES members (a job's 4 status bits).
    enum JobState {
        Funded,
        Terminal,
        Cancelled
    }

    /// A job's record: four packed words, kept in LibJobRing's reused slots.
    struct Job {
        address agent;
        uint40 createdAt;
        JobState state;
        uint48 ringId; // jobId + 1 while LibJobRing's slot holds this job
        address callback;
        uint96 budget;
        bytes32 intentId;
        uint128 minerPayment;
        uint128 protocolFee;
    }

    struct ValidatorProfile {
        address managerKey;    // cold key, == the registrant's address; only rotates operatorKey
        address operatorKey;   // hot key: signs receipts, participates in consensus
        bytes blsPubkey;       // 256 bytes, EIP-2537 native G2 encoding
        uint256 stakedMachina; // real, pulled from ds.machinaToken at registration
        bool active;           // recomputed on every registration/stake change
    }

    struct AppStorage {
        // ── Core ──────────────────────────────────────────────────────────────
        bool initialized;
        string startChain;
        uint256 chainId;
        uint256 nonce;
        uint256 nodeStartTime;
        uint256 lastHalvingTime;
        uint256 transactionReward;

        // ── Signer management ─────────────────────────────────────────────────
        mapping(address => bool) isValidSigner;
        address[] signersArr;
        mapping(address => Signer) signers;
        mapping(address => uint256) entryFees;

        // ── Reward system ─────────────────────────────────────────────────────
        mapping(uint256 => HalvingIntervals) halvingHistory;
        uint256 totalClaimIntervals;
        uint256 rewardsPerShare;
        mapping(address => uint256) lastRewardsPerShare;

        // ── Cross-chain transactions ───────────────────────────────────────────
        uint256 outboundIndex;
        mapping(uint256 => OutboundTransactions) outboundHistory;
        uint256 inboundIndex;
        mapping(uint256 => InboundTransactions) inboundHistory;

        // ── Signature / validation ────────────────────────────────────────────
        mapping(uint256 => mapping(address => bool)) signHistory;
        address distributionContract;
        mapping(string => mapping(string => uint256)) priceMapping;
        mapping(bytes32 => bool) usedHashes;

        // ── Retired: the old multi-owner auth struct (9 slots), kept as a gap so
        // no later field moves. The owner is LibDiamond's contractOwner (ERC-173).
        uint256[9] __retiredAuth;

        // ── Chain config ──────────────────────────────────────────────────────
        mapping(string => bool) isMainnet;

        // ── Subnet system ─────────────────────────────────────────────────────
        uint256 subnetRequestIndex;
        mapping(uint256 => bool) processedSubnetRequests;

        // ── Gas management (legacy, kept for backward compat) ───────────────────
        mapping(address => uint256) userGasBalances;

        // ── ERC20 allowances ──────────────────────────────────────────────────
        mapping(address => mapping(address => uint256)) erc20Allowances;

        // ── Withdrawal system ─────────────────────────────────────────────────
        address withdrawalManager;
        mapping(address => bool) withdrawalRequested;
        mapping(address => address) nodeManagers;

        // ── Subnet requests ───────────────────────────────────────────────────
        mapping(uint256 => SubnetRequest) subnetRequests;

        // ── Miner Registry ────────────────────────────────────────────────────
        uint256 minerCounter;
        mapping(uint256 => MinerRecord) minerRecords;
        mapping(bytes32 => bool) usedIntentIds; // unused: LibMinerIndex
        uint256[] deregisteredIds;

        // ── ERC20 token state (ERC20Facet) ────────────────────────────────────
        mapping(address => uint256) balances;
        mapping(address => mapping(address => uint256)) allowances;
        uint256 totalSupply;
        string _name;
        string _symbol;

        // ── WS Payment Escrow ─────────────────────────────────────────────────
        // escrowBalances, pendingWithdrawals, gasReserve, totalEscrowed and
        // agentDebt are unused since the ledger (LibLedger); never reuse them.
        address usdcToken;
        address machinaToken;
        mapping(address => uint256) escrowBalances;
        mapping(address => Withdrawal) pendingWithdrawals;

        // ── Unified wallet (gas reserve + subsidy pool) ────────────────────────
        mapping(address => uint256) gasReserve;
        uint256 gasSubsidyPool;
        uint256 gasUsdcRate;

        mapping(address => bool) blacklisted;
        mapping(bytes32 => bool) deliveryProcessed;
        mapping(address => uint256) userDelivered;

        // ── Settlement ────────────────────────────────────────────────────────
        mapping(uint256 => bytes32) epochMerkleRoot;
        mapping(uint256 => uint256) epochTotalMachina;
        mapping(uint256 => uint256) epochTotalUSDC;
        // Post-fee USDC actually swapped into MACHINA for the epoch (== usdcAfterFee).
        // Used as the claim denominator so miners share 100% of the swapped MACHINA.
        // Merkle leaves are already net (post-fee), so dividing by pre-fee epochTotalUSDC
        // would double-apply the protocol fee and strand ~2% of MACHINA per epoch.
        mapping(uint256 => uint256) epochNetUSDC;
        mapping(bytes32 => uint256) withdrawnAmount;
        // Per-miner payout override (maps slug keccak → payout address). If unset, defaults to msg.sender.
        mapping(bytes32 => address) minerPayoutAddress;
        mapping(uint256 => bool) epochSettled;
        mapping(uint256 => mapping(bytes32 => bool)) claimedInEpoch;

        // ── Fee / TWAP ────────────────────────────────────────────────────────
        uint256 protocolFeeBasisPoints;
        mapping(uint256 => uint256) epochSwapPrice;
        mapping(uint256 => uint256) epochUSDCForTWAP;

        // ── Treasury ──────────────────────────────────────────────────────────
        address payable treasury;

        // ── Validator registry (multi-validator, real BLS12-381 + real stake) ──
        // Merged BLS signing (TEL-33) + on-chain validator registry & staking
        // (TEL-40) into one registry rather than building two. See
        // docs/superpowers/specs/2026-09-07-bls-aggregate-signing-design.md.
        //
        // blsPubkey/aggregate signatures are `bytes` (256/128 bytes, EIP-2537
        // native encoding: 64-byte-padded Fp elements), NOT uint256[4]/
        // uint256[2], a BLS12-381 Fp coordinate is 381 bits and does not
        // fit in a uint256/32-byte word. Replaces the old single-key
        // uint256[4] blsPublicKey field (BN254-shaped, and unused/dev-mode
        // only) entirely.
        mapping(address => ValidatorProfile) validatorsByManager; // keyed by managerKey
        mapping(address => address) operatorToManager;             // reverse lookup
        address[] validatorList; // all registered manager keys, active or not
        // Split so a test/deploy setup can bypass one verification path
        // without silently disabling the other (submitEpoch and
        // transitionToTerminal are independent risk surfaces).
        bool blsBypassEpochEnabled; // explicit test-only flag, gates SettlementFacet.submitEpoch
        bool blsBypassJobEnabled;   // explicit test-only flag, gates JobFacet.transitionToTerminal

        // ── Agentic Commerce (ERC-8183) job system ────────────────────────────
        uint256 jobCounter;
        uint256 jobBasePrice;
        mapping(uint256 => Job) jobs;
        mapping(address => uint256[]) agentJobs;
        mapping(uint256 => bytes32) jobOutputHashes;

        // ── DEX swap (on-chain USDC → Machina) ────────────────────────────────
        address swapRouter;
        uint256 swapSlippageBPS;

        // ── Dynamic pricing (whitepaper §7.5) ────────────────────────────────
        // Base multiplier: 1.0x (10000 bps) for volumes below demandThresholds[0]
        // Tier thresholds: [1000, 10000, 100000, 1000000] (4 entries)
        // Tier multipliers: [15000, 25000, 50000, 100000] (4 entries, one per threshold)
        // Volume < 1000    → 10000 bps (1.0x)
        // Volume >= 1000   → 15000 bps (1.5x)
        // Volume >= 10000  → 25000 bps (2.5x)
        // Volume >= 100000 → 50000 bps (5.0x)
        // Volume >= 1000000 → 100000 bps (10.0x)
        uint256[4] demandThresholds;
        uint256[4] demandMultipliers;
        mapping(bytes32 => uint256) intentVolume24h;
        // Dedicated address (the Node) permitted to push 24h intent volumes on a
        // recurring basis via PricingFacet.setIntentVolumes. Set by the owner
        // (setVolumeOracle), so the per-epoch feed needs no owner call.
        address volumeOracle;

        // ── Collector Registry ─────────────────────────────────────────────────
        // NOTE: appended at end of struct to preserve storage slot layout of
        // pre-existing fields (do not reorder — see storage-collision incident).
        uint256 collectorCounter;
        mapping(uint256 => CollectorRecord) collectorRecords;
        mapping(bytes32 => bool) usedCollectorIntentIds;
        uint256[] deregisteredCollectorIds;

        // ── WASM Script Author Registry ────────────────────────────────────────
        uint256 wasmCounter;
        mapping(uint256 => WasmRecord) wasmRecords;
        // Key = wasmHash: a binary registers once, ever, by any author (never
        // released). Renamed from usedWasmIntentIds; names are not part of the
        // storage layout, so this occupies the same slot as before.
        mapping(bytes32 => bool) usedWasmRegistrations;
        uint256[] deregisteredWasmIds;

        // ── Intent Registry (many-to-many between intents and entities) ────────
        mapping(bytes32 => uint256[]) intentToEntities; // unused: LibMinerIndex
        mapping(uint256 => bytes32) entityIntentId; // unused: LibMinerIndex

        // ── Canonical intent registry (dynamic, governance-controlled) ─────────
        // Appended at END of AppStorage to preserve storage slot layout of
        // pre-existing fields (do not reorder — see storage-collision warning
        // in the Collector Registry section above). Key = keccak256(bytes(intent)).
        string[] canonicalIntentList;
        mapping(bytes32 => bool) isCanonicalIntentSet;
        mapping(bytes32 => uint256) canonicalIntentIndex; // 0-based position in canonicalIntentList; presence tracked by isCanonicalIntentSet
        bool canonicalIntentsSeeded; // one-time seed guard
        // stores the intent descriptions
        mapping(bytes32 => string) intentDescriptions; // keccak256(bytes(intent)) → human-readable description, upserted by LibCanonicalIntentOps._addIntent

        // ── Settlement submitter (audit 2026-07-30, finding C-01) ─────────────
        // APPENDED AT END — do not reorder (see storage-collision warnings above).
        //
        // submitEpoch() previously had no access control at all: any address
        // could settle any unsettled epoch, supply its own AgentDeduction[] to
        // drain every agent's escrow, and supply its own merkleRoot naming
        // itself as the sole claimant. Proven on-chain, see
        // contracts/script/FundsFlowProbe.s.sol.
        //
        // The BLS gate could not be the fix: the node never produces a BLS
        // signature (pkg/epoch/service.go hardcodes an empty one), pkg/crypto/bls
        // is keccak rather than a curve operation, and BLS.sol uses the scalar
        // field order as the base field prime so hashToG1 cannot land on the
        // curve. BLS is non-functional scaffolding on both sides; gating on it
        // would brick settlement entirely.
        //
        // Zero means "not configured" — see SettlementFacet._enforceCanSubmitEpoch
        // for the fallback chain kept for already-deployed diamonds.
        address settlementOracle;

        // ── Money-flow hardening (audit 2026-08-03, findings MF-01/05/08/09) ──
        // APPENDED AT END — do not reorder (see storage-collision warnings above).

        // Sum of every agent's escrowBalances. The diamond's real USDC balance must
        // never fall below this plus totalJobBudget, or agents cannot all withdraw.
        // Maintained by every write to escrowBalances so solvency is a cheap read
        // rather than an unbounded loop over agents.
        uint256 totalEscrowed;

        // Sum of budgets held for jobs still in the Funded state. Already debited
        // from escrow but not yet paid out, so it is owed to either the miner (on
        // terminal) or back to the agent (on cancel).
        uint256 totalJobBudget;

        // MACHINA bought by settled epochs that has not been claimed yet. Bounds
        // rescueERC20 so an owner cannot take miners' unclaimed rewards.
        uint256 totalMachinaOwed;

        // Unpaid delivery obligations, in uUSDC. submitEpoch used to silently
        // truncate a deduction to whatever the agent could afford, which is free
        // inference (MF-08). The shortfall is now recorded here and cleared on the
        // agent's next deposit; the knock gate refuses sessions while it is non-zero.
        // Whitepaper §8.6 requires exactly this ("the debt is recorded on-chain and
        // WebSocket delivery is suspended until the Agent replenishes").
        mapping(address => uint256) agentDebt;

        // Optional reference price for the swap slippage floor. address(0) — the
        // shipped default — means no floor is applied and the pool decides the rate
        // outright. See contracts/evm/interfaces/IPriceSource.sol for why the old
        // hardcoded 1:1 assumption was removed rather than replaced (finding C-05).
        address priceSource;

        // Highest epoch id ever settled. Written by submitEpoch; read by a
        // restarting node to resume its epoch counter.
        //
        // Audit 2026-08-03 (MF-14). The node used to recover its counter by
        // scanning epochSettled(0), (1), ... and stopping at the first false —
        // which is only correct if every epoch settles on-chain. For a time it
        // did not: an epoch with no accumulated USDC used to be skipped, so the
        // settled set was sparse and the scan stopped at the first quiet epoch.
        // A node that had settled epoch 8 restarted at 0, re-counted up, and
        // reverted with "already settled" on reaching 8, losing that epoch's
        // revenue, with agents undebited and miners uncredited.
        //
        // submitEpoch now submits every epoch, including zero-USDC ones, so the
        // settled set is dense going forward. This field still exists rather
        // than relying on that density: it also covers diamonds cut before this
        // field existed, and epochs settled before density shipped.
        //
        // The chain is the only authority that survives a DB loss, so the
        // high-water mark belongs here rather than being inferred.
        uint256 lastSettledEpoch;

        // ── Meta-transaction signature nonces (LibMetaTx, develop #188) ───────
        // RESERVED here: nothing on this branch reads it yet. #188 is on develop
        // and cut on the live testnet diamond (metaTxNonce(address) routes to
        // IntentRegistryFacet), so this slot is taken there. Declaring it keeps
        // the layout identical to develop's, so merging develop in is a no-op
        // for storage and nothing below lands on top of live nonces.
        //
        // APPENDED AT END — do not reorder.
        mapping(address => uint256) sigNonces;

        // ── Validator unbonding (TEL-40, #187) ──────────────────────────────
        // Keyed by managerKey. Hand-placed AFTER sigNonces exactly as #187's
        // own comment asked: a raw 3-way merge of these two branches can
        // interleave them into something that compiles but collides in
        // storage, and sigNonces is the one that is already live.
        //
        // Moving this down one slot is free today: verified 2026-09-18 that no
        // diamond has ever been cut from block-production — pendingUnbond,
        // initiateUnbond, recomputeActiveSet and getActiveValidators all
        // resolve to address(0) on the testnet diamond, while metaTxNonce
        // (#188) routes to IntentRegistryFacet. Once a diamond IS cut from
        // this branch, this ordering is frozen.
        mapping(address => UnbondRequest) pendingUnbonds;

        // ── Epoch block hash chain (Protocol_Randomness source) ─────────────
        // APPENDED LAST — do not reorder, and do not move above sigNonces or
        // pendingUnbonds: sigNonces is already deployed and holds live meta-tx
        // replay counters.
        //
        // Every communication-free selection in the protocol is seeded by the
        // previous epoch's block hash. epoch_blocks.parent_hash in Postgres used
        // to hold the previous epoch's MERKLE ROOT, which chains nothing: it
        // commits to neither the epoch id nor totalUSDC nor the deductions, so
        // altering an epoch does not invalidate its successors, and it is
        // derived from one node's database so no second validator can reproduce
        // it.
        //
        // Computed on-chain rather than in Go so the chain is derivable from
        // EpochBlockChained events alone, with zero trust in any node's
        // database. See LibEpochChain for the preimage.
        mapping(uint256 => bytes32) epochBlockHash;

        // Tip of the chain: the block hash of the most recently settled epoch,
        // whichever id that was. Deliberately not indexed by epochId - 1 — the
        // settled set cannot be assumed contiguous (audit MF-14), so the parent
        // is the last epoch actually chained, not the numerically preceding one.
        //
        // Zero means nothing has chained yet; LibEpochChain.GENESIS is
        // substituted at that point, so a stored parent hash is never zero.
        bytes32 latestEpochBlockHash;

        // ── State_Sequence (whitepaper v2 E.4) ──────────────────────────────
        // APPENDED LAST — do not reorder.
        //
        // The count of canonical submissions this diamond has accepted:
        // State_Sequence_new = State_Sequence_previous + 1. Not a ranking
        // Round_ID — timed-out rounds skip Round_IDs, and v2 A.7 needs +1
        // with no gaps, so ranking rounds bind Round_ID instead. Distinct from
        // lastSettledEpoch, which is an epoch id and deliberately skips —
        // the settled set is not contiguous (audit MF-14) — and from
        // epochSettled, which is a per-epoch replay guard and says nothing
        // about ordering.
        //
        // E.4 binds it into Consensus_Message and E.7 submits it with the
        // canonical state, where a verifier checks the sequence is the
        // expected successor. Maintained here so those have a value to read
        // that is not derived from any node's database.
        uint256 stateSequence;
        // The State_Sequence each settled epoch was accepted at — its position
        // in settlement order. Entitlement roots are ordered by it, not by
        // epoch id (EntitlementFacet).
        mapping(uint256 => uint256) epochStateSequence;

        // ── Frozen active set (whitepaper v2 6.1, E.4) ──────────────────────
        // APPENDED LAST — do not reorder.
        //
        // The validators who may sign for the current period: manager keys in
        // validatorList order, rewritten only by LibValidatorSetOps._recomputeActiveSet, which runs
        // once per accepted submission. Bit i of submitEpoch's signerBitmap is
        // activeSet[i]. validatorList cannot serve for that: withdraw() and
        // eviction swap-remove it at any time, so a bit could move to another
        // validator while signatures were being collected.
        address[] activeSet;

        // Validator_Set_ID in the Consensus_Message validators sign:
        // keccak256(abi.encode(block.chainid, address(this), activeSet)), written
        // together with activeSet. v2's Consensus_Message carries only Chain_ID,
        // so the diamond address goes in here — one set of keys must not be able
        // to replay a signature on another deployment on the same chain.
        bytes32 validatorSetId;

        // Whether anyone may register a validator, or only an owner. Closed at
        // launch: one validator runs the network, and an outsider joining the
        // active set would raise tau() past what it can sign alone.
        bool validatorRegistrationOpen;
    }

    function getStorage() internal pure returns (AppStorage storage ds) {
        bytes32 position = DIAMOND_STORAGE_POSITION;
        assembly {
            ds.slot := position
        }
    }
}
