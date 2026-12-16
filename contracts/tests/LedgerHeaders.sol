// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Vm.sol";
import "../evm/libraries/LibLedger.sol";
import "../evm/libraries/LibLedgerProof.sol";

/// Ledger headers for the suites that settle epochs: an empty root, or a
/// root with one leaf, both cut off now. "Now" is vm.getBlockTimestamp():
/// under via-IR a block.timestamp read can outlive a vm.warp.
library LedgerHeaders {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function empty() internal view returns (LibLedger.Header memory h) {
        h.cutoff = uint32(vm.getBlockTimestamp());
    }

    function oneLeaf(address a, uint64 charged, uint64 credited) internal view returns (LibLedger.Header memory h) {
        bytes32 leaf = LibLedgerProof.leafHash(a, charged, credited);
        h.tree = LibLedgerProof.nodeHash(leaf, charged, credited, bytes32(0), 0, 0);
        h.charged = charged;
        h.credited = credited;
        h.count = 1;
        h.cutoff = uint32(vm.getBlockTimestamp());
    }

    /// LibLedger.headerHash for a header in memory.
    function hash(LibLedger.Header memory h) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(LibLedger.HEADER_TAG, h.tree, h.charged, h.credited, h.x402Booked, h.count, h.cutoff)
        );
    }
}
