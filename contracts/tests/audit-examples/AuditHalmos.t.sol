// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "../../evm/libraries/LibLedgerProof.sol";

/// Symbolic checks for halmos (functions named check_*). forge test ignores them.
/// Run: halmos --contract AuditHalmos --loop 12 (counts up to 2^10 here).
contract AuditHalmos is Test {
    /// depth(count) is the least d >= 1 with 2^d >= count.
    function check_depth(uint256 count) public pure {
        vm.assume(count >= 1 && count <= 1024);
        uint256 d = LibLedgerProof.depth(count);
        assert((uint256(1) << d) >= count);
        assert(d == 1 || (uint256(1) << (d - 1)) < count);
    }

    /// Different (account, charged, credited) never give the same leaf hash.
    function check_leafHashInjective(address a, uint64 c, uint64 r, address a2, uint64 c2, uint64 r2) public pure {
        if (LibLedgerProof.leafHash(a, c, r) == LibLedgerProof.leafHash(a2, c2, r2)) {
            assert(a == a2 && c == c2 && r == r2);
        }
    }
}
