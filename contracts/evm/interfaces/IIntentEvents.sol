// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

/**
 * @title IIntentEvents
 * @notice Shared event definitions for IntentRegistryFacet and MinerRegistryFacet.
 *         Both facets inherit this interface so the IntentRegistered event is defined
 *         in one place only.
 */
interface IIntentEvents {
    event IntentRegistered(
        uint256 indexed registrationId,
        address indexed registrant,
        uint8 entityType,
        bytes32 intentId,
        string contentUrl,
        bytes32 contentHash
    );

    event EntityDeregistered(
        uint256 indexed registrationId,
        address indexed registrant,
        uint8 entityType
    );

    /**
     * @notice Emitted by registerWasm, alongside IntentRegistered.
     *
     * IntentRegistered carries only the hashed intentId, which is one-way: an
     * indexer reading the log cannot recover "CHAT_COMPLETION" from it without
     * a separate getWasm call, or a pre-built table of every canonical intent
     * name. This event carries the name itself.
     *
     * It exists as a SEPARATE event rather than a sixth field on
     * IntentRegistered because that event is shared — registerCollector and
     * MinerRegistryFacet.registerMiner emit it too. Adding a field changes its
     * topic0, and the node pins that hash at startup, so the change would make
     * it blind to miner and collector registrations as well, and unable to
     * parse the existing history it replays on resync.
     *
     * intentId is indexed so "every module registered for this intent" is a
     * server-side filter; intent is the same value unhashed, for display.
     */
    event WasmRegistered(
        uint256 indexed registrationId,
        address indexed author,
        bytes32 indexed intentId,
        string  intent,
        bytes32 wasmHash,
        string  wasmUrl,
        // Appended last, which keeps ABI DECODING backward compatible -- offsets
        // in the data blob are absolute, so a decoder that knows only the first
        // five fields still reads them correctly.
        //
        // It does NOT keep event DISPATCH compatible. topic0 is the hash of the
        // full signature, so adding a parameter gives this event a new topic0
        // and the listener's filter (listener.go, wasmRegisteredSigHash) stops
        // matching logs emitted before the upgrade. Those registrations are
        // recovered by reconcileWasmGaps, which rebuilds from getWasm by id
        // rather than from logs -- but that recovery must be confirmed after the
        // diamond cut, not assumed. See
        // docs/dev-docs/upgrade-2026-09-15-receipts-and-metatx.md.
        address feeAddress,
        // Appended last, same backward-compatible-decoding rationale as
        // feeAddress's own comment above — a decoder that only knows the
        // first seven fields still reads them correctly. New topic0 again,
        // so reconcileWasmGaps (not log replay) recovers registrations
        // around this cut; see docs/dev-docs/upgrade-2026-09-15-receipts-and-metatx.md.
        string wasmRunnableUrl
    );

    /**
     * @notice Emitted by registerBackupWasm — the single, admin-only,
     *         non-intent-specific fallback module every intent without its
     *         own champion falls back to.
     *
     * Deliberately a SEPARATE event from WasmRegistered rather than a shared
     * one filtered by a sentinel intentId: the node's listener routes
     * WasmRegistered through the full permissionless per-intent pipeline
     * (bond checks, candidate evaluation, hidden-verification-equivalent
     * gates). A backup registration must never be mistakable for one of
     * those by any code path that forgot to check who the author was, so it
     * gets its own topic0 and its own listener subscription instead of a
     * shared one with a flag to misread.
     */
    event BackupWasmRegistered(
        uint256 indexed registrationId,
        address indexed author,
        bytes32 wasmHash,
        string  wasmUrl
    );
}
