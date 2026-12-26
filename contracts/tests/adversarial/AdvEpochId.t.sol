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

    function test_farFutureEpochIdRefused() public {
        vm.expectRevert(bytes("epoch id too far ahead"));
        this.submitAs(uint256(type(uint32).max) - 1);
        vm.expectRevert(bytes("epoch id too far ahead"));
        this.submitAs(LibSettlementOps.MAX_EPOCH_SKIP + 1);
    }

    function test_fewEpochsAheadStillSettlesAndTheCounterMoves() public {
        _submit(LibSettlementOps.MAX_EPOCH_SKIP);
        assertEq(SettlementFacet(diamond).nextEpochToSettle(), LibSettlementOps.MAX_EPOCH_SKIP + 1);
        vm.warp(block.timestamp + 1 days);
        _submit(LibSettlementOps.MAX_EPOCH_SKIP + 1 + LibSettlementOps.MAX_EPOCH_SKIP);
        assertEq(SettlementFacet(diamond).nextEpochToSettle(), 2 * LibSettlementOps.MAX_EPOCH_SKIP + 2);
    }

    function submitAs(uint256 epoch) external {
        _submit(epoch);
    }
}
