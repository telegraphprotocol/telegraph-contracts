// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/DiamondStorage.sol";
import "../libraries/LibEpochChain.sol";
import "../libraries/LibMinerPayout.sol";
import "../libraries/LibPause.sol";
import "../libraries/LibGasRefund.sol";
import "../libraries/LibSettlementConfigOps.sol";
import "../libraries/LibBLSOps.sol";
import "../libraries/LibSettlementOps.sol";
import "../libraries/LibSettlementPace.sol";
import "../libraries/LibLedger.sol";
import "../libraries/LibEpochMeta.sol";
import "./ValidatorRegistryFacet.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract SettlementFacet {
    using DiamondStorage for DiamondStorage.AppStorage;

    event EpochSubmitted(uint256 indexed epochId, bytes32 merkleRoot, uint256 totalUSDC, uint256 totalMachina);
    event MinBlockSpacingSet(uint256 seconds_);

    /// @notice One link of the epoch block hash chain.
    /// @dev A NEW event rather than extra fields on EpochSubmitted: the
    /// explorer, the indexer and pkg/listener all decode EpochSubmitted by its
    /// current ABI and must keep working untouched. Replaying this event from
    /// the diamond's first settled epoch reconstructs the whole chain, and
    /// stateSequence makes each link's position in the sequence readable
    /// without a second call — E.7 has to submit it alongside the state.
    event EpochBlockChained(
        uint256 indexed epochId, bytes32 parentHash, bytes32 blockHash, uint256 stateSequence
    );

    // The settings' bodies (LibSettlementConfigOps) and BLS verification
    // (LibBLSOps) run from linked libraries through delegatecall on this
    // diamond's storage, so the facet deploys in one transaction under
    // EIP-7825. submitEpoch's logic, the functions, events and storage are
    // unchanged.

    // BLS key management (setBLSKey/getBLSKey) moved to the merged
    // TEL-33/TEL-40 registry, ValidatorRegistryFacet's registerValidatorProfile
    // and pubkeyOf. See docs/superpowers/specs/2026-09-07-bls-aggregate-signing-design.md.

    // ── DEX swap config ───────────────────────────────────────────────────────

    /// @notice The epoch a restarting node should resume at: one past the highest
    /// epoch ever settled, and 0 when nothing has settled yet.
    ///
    /// Returned as "next epoch" rather than "last settled" so zero is
    /// unambiguous — see the note in submitEpoch. Scanning epochSettled from 0 is
    /// not a valid substitute: some diamonds have epochs where the submitting
    /// node chose not to call submitEpoch at all, so the settled set on those
    /// cannot be assumed contiguous (audit MF-14).
    function nextEpochToSettle() external view returns (uint256) {
        return DiamondStorage.getStorage().lastSettledEpoch;
    }

    // ── Miner payout address ──────────────────────────────────────────────────
    //
    // The default payout is the `feeAddress` the miner supplied at registration
    // (see LibMinerPayout). The miner itself — the id's current owner —
    // may redirect it here, e.g. after losing control of that wallet; 0 resets
    // it to the feeAddress. No one else can: a lifetime entitlement is the
    // miner's (A.13), so no owner key can point it elsewhere. `minerKey` is
    // `bytes32(registrationId)`.

    event MinerPayoutAddressSet(bytes32 indexed minerKey, address payout);

    function setMinerPayoutAddress(bytes32 minerKey, address payout) external {
        LibSettlementConfigOps.setMinerPayoutAddress(minerKey, payout);
    }

    function getMinerPayoutAddress(bytes32 minerKey) external view returns (address) {
        return DiamondStorage.getStorage().minerPayoutAddress[minerKey];
    }

    // ── Epoch submission ──────────────────────────────────────────────────────
    //
    // Design note (see docs/design/epoch-job-separation.md):
    //   Epoch submission is a "dumb registry" operation — it records finality
    //   (Merkle root, BLS proof) and the ledger root (one fixed-size header,
    //   LibLedger), which moves money only when it activates. Gas cost does
    //   not scale with users or with ERC-8183 jobs, matching the whitepaper
    //   §6.5 "dumb registry" intent. It is NOT flat overall: real BLS
    //   verification adds an O(signerCount)
    //   cost, pulling up to tau(N) pubkeys (up to 43 at N=64) out of storage
    //   and aggregating them before the pairing check, so gas now also
    //   scales with how many validators signed. blsBypassEpochEnabled skips
    //   this cost entirely when set.
    //
    //   Job resolution (transitioning a job from Funded → Terminal) is handled
    //   separately via JobFacet.transitionToTerminal(), which can be called
    //   independently after the epoch is settled. This keeps epoch submission
    //   decoupled from job count, per the whitepaper §6.5 intent, and
    //   decouples the two systems.

    function submitEpoch(
        uint256 epochId,
        bytes32 merkleRoot,
        bytes calldata aggSig,
        uint256 signerBitmap,
        uint256 totalUSDC,
        LibLedger.Header calldata ledger
    ) external {
        uint256 startGas = gasleft();
        LibSettlementOps.submit(epochId, merkleRoot, aggSig, signerBitmap, totalUSDC, ledger);
        LibGasRefund.refund(startGas); // the node key's gas, from the Gas Subsidy Pool
    }

    /// @notice The least time between two accepted blocks, in seconds (0 =
    /// off, at most 3 days). Owner only.
    function setMinBlockSpacing(uint256 seconds_) external {
        LibSettlementOps.setMinSpacing(seconds_);
    }

    function minBlockSpacing() external view returns (uint256) {
        return LibSettlementPace.layout().minSpacing;
    }

    // ── Miner rewards ─────────────────────────────────────────────────────────
    //
    // Claimed from EntitlementFacet.claimMinerEntitlement against the Miner
    // entitlement root (lifetime MACHINA per registration id, whitepaper v2
    // H.6). The payout address resolves through LibMinerPayout — the miner's
    // registered feeAddress (audit MF-02) — so there is one definition of it.

    /// @notice Resolve where a miner's rewards would be sent.
    function minerPayout(uint256 registrationId) external view returns (address) {
        return LibMinerPayout.payoutOf(DiamondStorage.getStorage(), registrationId);
    }

    function epochSettled(uint256 epochId) external view returns (bool) {
        return LibEpochMeta.settled(epochId);
    }

    function epochMerkleRoot(uint256 epochId) external view returns (bytes32) {
        return DiamondStorage.getStorage().epochMerkleRoot[epochId];
    }

    function epochTotalUSDC(uint256 epochId) external view returns (uint256) {
        return LibEpochMeta.totalUSDC(epochId);
    }

    /// @notice This epoch's block hash, or zero if the epoch never settled.
    /// @dev Zero is unambiguous here: a chained block can never hash to zero,
    /// and an unsettled epoch is never written.
    function epochBlockHashOf(uint256 epochId) external view returns (bytes32) {
        return DiamondStorage.getStorage().epochBlockHash[epochId];
    }

    /// @notice Tip of the epoch block hash chain — the Protocol_Randomness the
    /// next Block Builder selection and hidden sampling derive from.
    /// @dev Returns LibEpochChain.GENESIS before anything has settled, so a
    /// caller never has to special-case an empty chain.
    function latestBlockHash() external view returns (bytes32) {
        bytes32 tip = DiamondStorage.getStorage().latestEpochBlockHash;
        return tip == bytes32(0) ? LibEpochChain.GENESIS : tip;
    }

    /// @notice Count of finalized state transitions applied by this diamond
    /// (whitepaper v2 E.4). Zero before anything has settled.
    /// @dev Advances once per accepted submission. NOT an epoch id (not
    /// interchangeable with nextEpochToSettle) and NOT a ranking Round_ID:
    /// both of those skip, this does not. A caller submitting canonical state
    /// under E.7 references stateSequence() + 1 as the expected successor.
    function stateSequence() external view returns (uint256) {
        return DiamondStorage.getStorage().stateSequence;
    }

    /// @notice The epoch's own post-fee USDC for Miner settlement. Its period's U_N
    /// (swapPeriod(epochId).usdcIn) adds any direct jobs folded into it.
    function epochNetUSDC(uint256 epochId) external view returns (uint256) {
        return LibEpochMeta.netUSDC(epochId);
    }

    // ── Settlement submitter authorization (audit 2026-07-30, C-01) ───────────

    event SettlementOracleSet(address indexed oldOracle, address indexed newOracle);

    /// @notice Set the address permitted to call submitEpoch.
    ///
    /// "Oracle" here means "the address the protocol trusts to submit epoch
    /// results", not an external price feed. In whitepaper terms (§6.5) this is
    /// the **Block Builder**: exactly one active Validator is elected per epoch
    /// via BlockBuilderIndex = H(BlockHash_(e-1) ‖ "block" ‖ e) mod |V|, and it
    /// alone submits the Epoch_State_Root.
    ///
    /// Telegraph currently runs a single node, so |V| == 1 and that node is
    /// always the elected builder — hence a single configured address, set to
    /// the node's on-chain identity (the address behind VALIDATOR_KEY). This
    /// mirrors how PricingFacet.setVolumeOracle designates the pricing pusher.
    ///
    /// WHEN MOVING TO MULTI-NODE this must become a validator-set membership
    /// check plus the deterministic per-epoch builder election above, with the
    /// 120-second promotion fallback to the next validator in sequence. A
    /// single address will silently centralise settlement otherwise.
    ///
    /// The owner does not gate submitEpoch itself and cannot submit: settlement
    /// is an automated per-epoch loop run by this key; the owner only rotates it.
    function setSettlementOracle(address oracle) external {
        LibSettlementConfigOps.setSettlementOracle(oracle);
    }

    function settlementOracle() external view returns (address) {
        return DiamondStorage.getStorage().settlementOracle;
    }

    event PausedSet(bool paused);

    /// @notice The owner's emergency stop for everything the node key does with
    /// money (audit F-03; see LibPause). Users can still deposit, withdraw and
    /// claim live roots while it is on. Pause and unpause are separate
    /// selectors so an access manager can give them to different tiers.
    function pause() external {
        LibSettlementConfigOps.setPaused(true);
    }

    function unpause() external {
        LibSettlementConfigOps.setPaused(false);
    }

    function paused() external view returns (bool) {
        return LibPause.layout().paused;
    }



}