// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";
import "./LedgerFacet.t.sol";

/// Gas the protocol pays per epoch, measured the way a fresh transaction sees it
/// (storage cooled before each call). Execution gas only: add 21,000 and the
/// calldata for a transaction's total. BLS is bypassed here, so submitEpoch's
/// signature check (≈114k on chain) is not in these numbers.
///
///   forge test --match-contract GasBenchmark -vv
contract GasBenchmarkTest is FlywheelFixture {
    struct Cost {
        uint256 gas;
        uint256 newSlots; // zero → non-zero: 20k each (22.1k cold)
        uint256 changedSlots; // non-zero → other value: 2.9k each (5k cold)
    }

    function _begin() internal {
        vm.cool(diamond);
        vm.cool(address(usdc));
        vm.startStateDiffRecording();
    }

    function _end() internal returns (Cost memory c) {
        c.gas = vm.lastCallGas().gasTotalUsed;
        (c.newSlots, c.changedSlots) = _writes(vm.stopAndReturnStateDiff());
    }

    function _submit(uint256 epochId, LibLedger.Header memory h) internal returns (Cost memory c) {
        _begin();
        vm.prank(keeper);
        SettlementFacet(diamond).submitEpoch(epochId, bytes32(epochId), hex"", 0, 0, h);
        c = _end();
    }

    function _activate(uint64 seq) internal returns (Cost memory c) {
        vm.warp(vm.getBlockTimestamp() + 1 hours); // via-IR caches block.timestamp
        _begin();
        vm.prank(keeper);
        LedgerFacet(diamond).activateLedger(seq);
        c = _end();
    }

    /// Distinct storage slots written: newly set, and changed.
    function _writes(Vm.AccountAccess[] memory acc) internal pure returns (uint256 fresh, uint256 changed) {
        uint256 total;
        for (uint256 i = 0; i < acc.length; i++) {
            total += acc[i].storageAccesses.length;
        }
        bytes32[] memory seen = new bytes32[](total);
        uint256 k;
        for (uint256 i = 0; i < acc.length; i++) {
            for (uint256 j = 0; j < acc[i].storageAccesses.length; j++) {
                Vm.StorageAccess memory s = acc[i].storageAccesses[j];
                if (!s.isWrite || s.reverted || s.previousValue == s.newValue) continue;
                bytes32 key = keccak256(abi.encode(s.account, s.slot));
                bool dup;
                for (uint256 m = 0; m < k; m++) {
                    if (seen[m] == key) dup = true;
                }
                if (dup) continue;
                seen[k++] = key;
                if (s.previousValue == bytes32(0)) fresh++;
                else changed++;
            }
        }
    }

    function _log(string memory what, Cost memory c) internal {
        emit log_named_string(
            what,
            string.concat(
                vm.toString(c.gas),
                " gas, ",
                vm.toString(c.newSlots),
                " new slots, ",
                vm.toString(c.changedSlots),
                " changed slots"
            )
        );
    }

    /// submitEpoch carries a fixed-size ledger header, so its cost no longer
    /// depends on how many agents paid. Activation moves the money a delay later.
    function test_gas_ledgerRoots() public {
        _setDelay(1 hours);
        _deposit(100 * USDC);
        Cost memory first = _submit(1, _emptyHeader());
        Cost memory actEmpty = _activate(1);
        Cost memory leaf = _submit(2, _oneLeafHeader(agent, uint64(1 * USDC), 0));
        Cost memory act = _activate(2);
        for (uint64 e = 3; e <= 17; e++) {
            _submit(e, _oneLeafHeader(agent, uint64(e * USDC), 0));
            _activate(e);
        }
        Cost memory steady = _submit(18, _oneLeafHeader(agent, uint64(18 * USDC), 0)); // ring slot 2 again
        _log("submitEpoch, first root, empty", first);
        _log("submitEpoch, second root, one leaf", leaf);
        _log("submitEpoch, steady (ring slot reused)", steady);
        _log("activateLedger, empty root", actEmpty);
        _log("activateLedger, with revenue", act);
        assertLt(steady.newSlots, leaf.newSlots, "a reused ring slot creates no new slots");
    }

    /// The user's own transactions.
    function test_gas_ledgerUsers() public {
        address payer = address(0x402402);
        usdc.mint(agent, 20 * USDC);
        vm.prank(agent);
        usdc.approve(diamond, 20 * USDC);

        _begin();
        vm.prank(agent);
        LedgerFacet(diamond).depositUSDC(10 * USDC);
        Cost memory dep1 = _end();
        _begin();
        vm.prank(agent);
        LedgerFacet(diamond).depositUSDC(10 * USDC);
        Cost memory dep2 = _end();
        _begin();
        vm.prank(agent);
        LedgerFacet(diamond).requestWithdraw(5 * USDC);
        Cost memory req = _end();
        _begin();
        vm.prank(payer); // a pure x402 payer: its first request creates its account slot
        LedgerFacet(diamond).requestWithdraw(1 * USDC);
        Cost memory reqNew = _end();

        // A root of 1,024 leaves (depth 10) cut off past the request lag.
        LedgerTestTree.Leaf[] memory ls = new LedgerTestTree.Leaf[](1024);
        for (uint256 i = 0; i < ls.length; i++) {
            ls[i] = LedgerTestTree.Leaf(address(uint160(0x100000 + i)), 1, 0);
        }
        ls[0] = LedgerTestTree.Leaf(agent, uint64(1 * USDC), 0);
        (bytes32 tree, uint64 charged, uint64 credited, bytes[] memory paths) = LedgerTestTree.build(ls);
        vm.warp(vm.getBlockTimestamp() + LibLedger.REQUEST_LAG);
        LibLedger.Header memory h =
            LibLedger.Header(tree, charged, credited, 0, uint32(ls.length), uint32(vm.getBlockTimestamp()));
        vm.prank(keeper);
        SettlementFacet(diamond).submitEpoch(1, bytes32(uint256(1)), hex"", 0, 0, h);

        LibLedger.LeafProof[] memory ps = new LibLedger.LeafProof[](1);
        ps[0] = LibLedger.LeafProof(0, agent, uint64(1 * USDC), 0, paths[0]);
        _begin();
        vm.prank(agent);
        LedgerFacet(diamond).executeWithdraw(1, ps);
        Cost memory exec = _end();

        _log("depositUSDC, first", dep1);
        _log("depositUSDC, later", dep2);
        _log("requestWithdraw", req);
        _log("requestWithdraw, first for an x402 payer", reqNew);
        _log("executeWithdraw, depth 10", exec);
        assertEq(usdc.balanceOf(agent), 5 * USDC, "paid the request");
    }
}
