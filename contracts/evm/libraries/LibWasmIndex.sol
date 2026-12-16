// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

/// @title LibWasmIndex
/// @notice WASM modules by intent, kept apart from miners (audit AUD-03). Miner
/// and WASM ids come from separate counters, both from 1, and both used to
/// write one index keyed by the bare id (intentToEntities / entityIntentId): a
/// WASM at a miner's number overwrote the miner's entry, so the miner vanished
/// from its intent and was listed under the WASM's. Miners are in LibMinerIndex;
/// WASMs are listed here, by the intent their record names.
library LibWasmIndex {
    bytes32 internal constant POSITION = keccak256("telegraph.wasmindex.v1");

    struct Layout {
        mapping(bytes32 => uint256[]) intentToWasms;
    }

    function layout() internal pure returns (Layout storage l) {
        bytes32 position = POSITION;
        assembly {
            l.slot := position
        }
    }
}
