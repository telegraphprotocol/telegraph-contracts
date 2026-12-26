// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibPause.sol";
import "./LibEpochChain.sol";
import "./LibQuorum.sol";
import "./LibEpochMeta.sol";
import "./LibLedger.sol";
import "./LibLedgerOps.sol";
import "./LibSettlementPace.sol";
import "./LibDiamond.sol";
import "../facets/ValidatorRegistryFacet.sol";

/// @title LibSettlementOps
/// @notice The body of SettlementFacet's epoch settlement: submitEpoch. The
/// facet's notes apply unchanged. The block carries a fixed-size ledger header
/// (LibLedger) instead of per-agent deductions, so one transaction always fits.
///
/// A linked library run through delegatecall on the diamond's storage with
/// the caller's msg.sender; separate only so the facet deploys in one
/// transaction under EIP-7825.
library LibSettlementOps {
    using DiamondStorage for DiamondStorage.AppStorage;

    /// Protocol_Version in the Consensus_Message validators sign (whitepaper
    /// v2 E.4). Must equal pkg/crypto/bls.ProtocolVersion.
    uint256 internal constant PROTOCOL_VERSION = 2;

    /// How far past nextEpochToSettle an epoch id may be; a far id would
    /// strand the node's counter for good (Talha's audit finding 9).
    uint256 internal constant MAX_EPOCH_SKIP = 4096;

    struct Header {
        bytes32 parentBlockHash;
        bytes32 chainedHash;
        uint256 newStateSequence;
    }

    // Same signatures as SettlementFacet's, so the logs are identical.
    event EpochBlockChained(uint256 indexed epochId, bytes32 parentHash, bytes32 blockHash, uint256 stateSequence);
    event EpochSubmitted(uint256 indexed epochId, bytes32 merkleRoot, uint256 totalUSDC, uint256 totalMachina);
    event MinBlockSpacingSet(uint256 seconds_);

    /// @notice submitEpoch. No money moves here: the ledger root moves it
    /// when it activates (LibLedgerOps).
    function submit(
        uint256 epochId,
        bytes32 merkleRoot,
        bytes calldata aggSig,
        uint256 signerBitmap,
        uint256 totalUSDC,
        LibLedger.Header calldata ledger
    ) external {
        DiamondStorage.AppStorage storage ds = _open(epochId);
        // Hoisted above the BLS gate because the block hash commits to it
        // unconditionally — an epoch settled on a diamond running the bypass
        // must chain exactly the same way as one settled under a real quorum.
        Header memory h =
            _verify(ds, epochId, merkleRoot, aggSig, signerBitmap, totalUSDC, LibLedger.headerHash(ledger));
        _chain(ds, epochId, merkleRoot, totalUSDC, h);
        LibLedgerOps.accept(epochId, h.newStateSequence, ledger);
        // totalMachina is always 0: no token is bought. Kept so the event's
        // signature, and the node's decoding of it, do not change.
        emit EpochSubmitted(epochId, merkleRoot, totalUSDC, 0);
    }

    /// The guards every submission passes.
    function _open(uint256 epochId) private view returns (DiamondStorage.AppStorage storage ds) {
        ds = DiamondStorage.getStorage();
        LibPause.whenNotPaused();
        require(!LibEpochMeta.settled(epochId), "already settled");
        // The node reads nextEpochToSettle (epochId + 1) as a uint32 (audit 2026-12-14 N3).
        require(epochId < type(uint32).max, "epoch id over uint32");
        // Audit 2026-07-30 C-01: this decides who may claim the epoch's
        // revenue. See _enforceCanSubmitEpoch.
        _enforceCanSubmitEpoch(ds);
        require(epochId <= ds.lastSettledEpoch + MAX_EPOCH_SKIP, "epoch id too far ahead");
        LibSettlementPace.Layout storage pace = LibSettlementPace.layout();
        require(
            pace.lastAcceptedAt == 0 || block.timestamp >= uint256(pace.lastAcceptedAt) + pace.minSpacing,
            "too soon after the last block"
        );
    }

    /// @notice D-C06: the least time between two accepted blocks (0 = off), at
    /// most 3 days (the longest a node's block may run).
    function setMinSpacing(uint256 seconds_) external {
        LibDiamond.enforceIsContractOwner();
        require(seconds_ <= 3 days, "spacing above 3 days");
        LibLedger.requireRingFits(LibLedger.delay(), seconds_);
        LibSettlementPace.layout().minSpacing = uint64(seconds_);
        emit MinBlockSpacingSet(seconds_);
    }

    function _verify(
        DiamondStorage.AppStorage storage ds,
        uint256 epochId,
        bytes32 merkleRoot,
        bytes calldata aggSig,
        uint256 signerBitmap,
        uint256 totalUSDC,
        bytes32 ledgerHash
    ) private view returns (Header memory h) {
        // LibEpochMeta.setChained checks the same bound.
        require(totalUSDC <= type(uint96).max, "epoch total too large");
        // The block this submission will chain, and the State_Sequence it will
        // create. Computed before the BLS gate because validators sign both:
        // the block hash is the Protocol_State_Root of the Consensus_Message.
        bytes32 parentBlockHash = ds.latestEpochBlockHash;
        if (parentBlockHash == bytes32(0)) {
            parentBlockHash = LibEpochChain.GENESIS;
        }
        bytes32 chainedHash = LibEpochChain.blockHash(parentBlockHash, epochId, merkleRoot, totalUSDC, ledgerHash);
        uint256 newStateSequence = ds.stateSequence + 1;
        h = Header(parentBlockHash, chainedHash, newStateSequence);

        if (!ds.blsBypassEpochEnabled) {
            // Whitepaper v2 E.4's Consensus_Message:
            // H(Chain_ID ‖ Protocol_Version ‖ Validator_Set_ID ‖ State_Sequence ‖ Protocol_State_Root).
            //
            // - State_Sequence is the value this submission creates, so a
            //   signature over any other sequence fails: that is what enforces
            //   A.7's +1 rule, not a separate check.
            // - Protocol_State_Root is the chained block hash. It commits to
            //   epochId, merkleRoot, totalUSDC and the ledger header, so the
            //   audit 2026-07-30 C-03 fix (what moves money is covered by the
            //   signature) still holds, and so does the parent: the quorum
            //   signs the Protocol_Randomness chain itself.
            // - Validator_Set_ID commits to the chain id, this diamond's
            //   address and the frozen set, so a signature cannot replay on
            //   another deployment or after the set changes.
            //
            // Must match pkg/crypto/bls's ConsensusMessageHash exactly.
            bytes32 message = keccak256(
                abi.encode(block.chainid, PROTOCOL_VERSION, ds.validatorSetId, newStateSequence, chainedHash)
            );

            // tau of the frozen active set signed it (LibQuorum, shared with
            // JobFacet.transitionToTerminal).
            LibQuorum.verify(ds, message, aggSig, signerBitmap);
        }
        // blsBypassEpochEnabled: explicit test-only escape hatch
        // (ValidatorRegistryFacet.setBLSBypass), never implicit like the old
        // "blsPublicKey[0] == 0" convention.
    }

    function _chain(
        DiamondStorage.AppStorage storage ds,
        uint256 epochId,
        bytes32 merkleRoot,
        uint256 totalUSDC,
        Header memory h
    ) private {
        bytes32 parentBlockHash = h.parentBlockHash;
        bytes32 chainedHash = h.chainedHash;
        uint256 newStateSequence = h.newStateSequence;
        ds.epochMerkleRoot[epochId] = merkleRoot;
        // Settled, its total and its sequence, in one slot (LibEpochMeta).
        LibEpochMeta.setChained(epochId, totalUSDC, newStateSequence);
        LibSettlementPace.layout().lastAcceptedAt = uint64(block.timestamp);

        // High-water mark for a restarting node (audit MF-14). epochSettled alone
        // is not enough to recover the counter: some diamonds have epochs where the
        // submitting node chose not to call this function at all, so the settled
        // set on those cannot be assumed contiguous and cannot be scanned for it.
        //
        // Stored as epochId + 1 so that zero unambiguously means "nothing has ever
        // settled". Storing the id itself cannot distinguish a fresh diamond from
        // one that has settled epoch 0, and epoch 0 is the very first epoch a node
        // runs — so the ambiguity would fire on the first restart of every new
        // deployment, which is exactly when it is least likely to be noticed.
        if (epochId + 1 > ds.lastSettledEpoch) {
            ds.lastSettledEpoch = epochId + 1;
        }

        // ── Epoch block hash chain ────────────────────────────────────────────
        //
        // Placed here, after the replay guard and the signature check and in the
        // same state-mutation block that writes epochMerkleRoot/epochTotalUSDC,
        // so a link is only ever added for an epoch that actually settled.
        //
        // The parent is the previous chain TIP, not epochId - 1: the settled set
        // is not necessarily contiguous (audit MF-14), and submitEpoch does not
        // require ids to arrive in order. Chaining in settlement order keeps the
        // chain linear and exactly reproducible by replaying EpochBlockChained
        // in block order.
        //
        // chainedHash itself is computed above the BLS gate, since validators
        // sign it.
        ds.epochBlockHash[epochId] = chainedHash;
        ds.latestEpochBlockHash = chainedHash;

        // Whitepaper v2 E.4: State_Sequence_new = State_Sequence_previous + 1.
        // One transition per ACCEPTED canonical submission (today that is one
        // per settled epoch), so it advances exactly here, in the same block
        // of writes as the chain link it belongs to. It counts accepted
        // submissions, NOT epoch ids and NOT ranking Round_IDs: an epoch the
        // node never submitted, or a ranking round that timed out, leaves a
        // gap in those ids and none in the sequence.
        ds.stateSequence = newStateSequence;

        emit EpochBlockChained(epochId, parentBlockHash, chainedHash, newStateSequence);

        // Whitepaper §5.2: the active set recomputes "at each epoch
        // boundary" -- this transaction already IS that boundary (once
        // per epoch, already gated by _enforceCanSubmitEpoch above), so
        // trigger the recompute here rather than inventing a separate
        // epoch-boundary detection mechanism. Runs unconditionally
        // (bypass or not) since a validator's active status shouldn't
        // depend on whether BLS verification happened to be bypassed.
        // It also freezes the set, and its Validator_Set_ID, that must sign
        // the NEXT submission (v2 6.1).
        //
        // Deliberately AFTER the chain write above: this is a cross-facet
        // external call, so every storage write this epoch depends on lands
        // first.
        ValidatorRegistryFacet(address(this)).recomputeActiveSet();
    }

    /// @dev Fallback chain exists so diamonds deployed before this fix are not
    /// bricked by an upgrade: if settlementOracle was never set, the pricing
    /// volumeOracle (same node key in every deployment we have) is accepted.
    /// Once setSettlementOracle has been called, only that address may settle.
    /// The owner is not accepted: it rotates the key, it never acts as the node.
    function _enforceCanSubmitEpoch(DiamondStorage.AppStorage storage ds) private view {
        address oracle = ds.settlementOracle != address(0) ? ds.settlementOracle : ds.volumeOracle;
        require(oracle != address(0) && msg.sender == oracle, "not authorized to submit epoch");
    }
}
