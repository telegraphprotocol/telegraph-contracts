// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "../evm/libraries/GenesisIntents.sol";

/// Talha's audit finding 17: CVSS is a number, so CVE_LOOKUP is deterministic; a hybrid kind makes a fresh deploy refuse it.
contract GenesisIntentKindsTest is Test {
    function test_cveLookupIsDeterministic() public pure {
        assertEq(GenesisIntents.list()[26], "CVE_LOOKUP");
        assertEq(GenesisIntents.kinds()[26], 1);
    }
}
