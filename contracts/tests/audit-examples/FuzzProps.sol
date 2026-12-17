// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../../evm/libraries/LibBounds.sol";
import "../../evm/libraries/LibLedgerProof.sol";

/// Standalone target for medusa and echidna (no Foundry cheatcodes needed).
/// Properties are `property_*` (medusa) or `echidna_*` with prefix set to
/// property_ in the config (echidna); the assert in checkDepth is for assertion mode.
contract FuzzProps {
    bool internal wasSet;
    uint256 internal a;
    uint256 internal b;
    uint256 internal c;
    uint256 internal d;

    /// The fuzzer calls this with random values; out-of-range ones revert and are dropped.
    function setBounds(uint256 w, uint256 x, uint256 y, uint256 z) public {
        LibBounds.set(w, x, y, z);
        (a, b, c, d) = (w, x, y, z);
        wasSet = true;
    }

    /// What was stored is what is read back.
    function property_boundsRoundTrip() public view returns (bool) {
        if (!wasSet) return true;
        (uint256 p, uint256 q, uint256 r, uint256 s) = LibBounds.get();
        return p == a && q == b && r == c && s == d;
    }

    /// Miners always keep a share of at most 100%, set or not.
    function property_minMinerBpsAtMost10000() public view returns (bool) {
        (,,, uint256 s) = LibBounds.get();
        return s <= 10_000;
    }

    /// Assertion mode: depth(n) is the least d >= 1 with 2^d >= n.
    function checkDepth(uint256 n) public pure {
        n = (n % 1_000_000) + 1;
        uint256 dep = LibLedgerProof.depth(n);
        assert((uint256(1) << dep) >= n);
        assert(dep == 1 || (uint256(1) << (dep - 1)) < n);
    }
}
