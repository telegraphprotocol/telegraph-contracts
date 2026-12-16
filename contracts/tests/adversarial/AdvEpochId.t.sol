// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./AdvBase.sol";

/// Audit 2026-12-14 N3: the node resumes at uint32(nextEpochToSettle()), so an
/// epoch id whose mark (id + 1) passes uint32 must be refused.
contract AdvEpochIdTest is AdvBase {
    function _submit(uint256 epoch) internal {
        LibEntitlement.Roots memory none;
        LibLedger.Header memory h;
        h.cutoff = uint32(vm.getBlockTimestamp());
        vm.prank(node);
        SettlementFacet(diamond).submitEpoch(epoch, LibEntitlement.protocolStateRoot(none), hex"", 0, 0, h);
    }

    function test_N3_epochIdOverUint32Refused() public {
        vm.expectRevert(bytes("epoch id over uint32"));
        this.submitAs(uint256(type(uint32).max));
        vm.expectRevert(bytes("epoch id over uint32"));
        this.submitAs(uint256(type(uint32).max) + 1);
    }

    function test_N3_largestEpochIdKeepsTheMarkInUint32() public {
        _submit(uint256(type(uint32).max) - 1);
        assertEq(SettlementFacet(diamond).nextEpochToSettle(), type(uint32).max);
    }

    function submitAs(uint256 epoch) external {
        _submit(epoch);
    }
}
