// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";
import "../evm/facets/WalletFacet.sol";

/// The protocol funds the node's settlement transactions from the Gas Subsidy
/// Pool (Ahmed, 2026-10-03: "we fund the submissions"). Only the node key is
/// refunded, only for its protocol duties, at most at the owner's gas price
/// cap, and an empty pool never blocks settlement.
contract GasRefundTest is FlywheelFixture {
    function setUp() public override {
        super.setUp();
        // The test diamond already routes the pool itself (DiamondTestHelper).
        bytes4[] memory sel = new bytes4[](4);
        sel[0] = WalletFacet.setGasRefundMaxPrice.selector;
        sel[1] = WalletFacet.gasRefundMaxPrice.selector;
        sel[2] = WalletFacet.setGasRefundOverhead.selector;
        sel[3] = WalletFacet.gasRefundOverhead.selector;
        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](1);
        cuts[0] = IDiamondCut.FacetCut(address(new WalletFacet()), IDiamondCut.FacetCutAction.Add, sel);
        IDiamondCut(diamond).diamondCut(cuts, address(0), "");
        WalletFacet(payable(diamond)).fundGasSubsidyPool{value: 1 ether}();
        // A live node key holds ETH. An empty account would add EIP-161's
        // 25,000 account-creation gas to the first refund, which no real
        // settlement pays.
        vm.deal(keeper, 1 ether);
        vm.deal(owner, 1 ether);
    }

    function _setCap(uint256 wei_) internal {
        WalletFacet(payable(diamond)).setGasRefundMaxPrice(wei_);
    }

    /// Settles epoch `id` as `who` at `price`; returns gas used and what `who` got back.
    function _submitAs(address who, uint256 id, uint256 price) internal returns (uint256 used, uint256 refund) {
        vm.txGasPrice(price);
        uint256 before = who.balance;
        vm.prank(who);
        uint256 g = gasleft();
        SettlementFacet(diamond).submitEpoch(id, bytes32(id), hex"", 0, 0, _emptyHeader());
        used = g - gasleft();
        refund = who.balance - before;
    }

    function test_gasRefund_paysTheNodeKeyBackFromThePool() public {
        _setCap(100 gwei);
        vm.cool(diamond);
        vm.startStateDiffRecording();
        (, uint256 refund) = _submitAs(keeper, 1, 10 gwei);
        uint256 cost = _netCost(10 gwei);
        bytes memory data =
            abi.encodeCall(SettlementFacet.submitEpoch, (1, bytes32(uint256(1)), hex"", 0, 0, _emptyHeader()));
        assertLe(refund, cost, "never above the net cost");
        assertGe(refund, _refundFloor(cost, data, 10 gwei), "short by more than the design leaves out");
        assertEq(WalletFacet(payable(diamond)).gasSubsidyPoolBalance(), 1 ether - refund, "paid from the pool");
    }

    /// A batching contract would be paid the base tx cost once per call.
    function test_gasRefund_noRefundToAContractCaller() public {
        _setCap(100 gwei);
        vm.etch(keeper, hex"00"); // a contract that accepts ETH
        uint256 pool = WalletFacet(payable(diamond)).gasSubsidyPoolBalance();
        (, uint256 refund) = _submitAs(keeper, 1, 10 gwei);
        assertTrue(SettlementFacet(diamond).epochSettled(1), "still settles");
        assertEq(refund, 0, "no refund to a contract");
        assertEq(WalletFacet(payable(diamond)).gasSubsidyPoolBalance(), pool);
    }

    function test_gasRefund_cappedAtTheOwnersMaxPrice() public {
        _setCap(10 gwei);
        (uint256 used, uint256 refund) = _submitAs(keeper, 1, 1000 gwei);
        assertLt(refund, (used + 40_000) * 10 gwei, "a stolen key bidding up gas is refunded at the cap");
        assertGt(refund, 0);
    }

    function test_gasRefund_offUntilTheOwnerSetsACap() public {
        (, uint256 refund) = _submitAs(keeper, 1, 10 gwei);
        assertEq(refund, 0);
        assertEq(WalletFacet(payable(diamond)).gasSubsidyPoolBalance(), 1 ether);
    }

    /// Publishing roots is permissionless; a stranger doing it pays its own gas,
    /// or anyone could drain the pool by calling public duties.
    function test_gasRefund_onlyTheNodeKey() public {
        _setCap(100 gwei);
        _settle(1, LibEntitlement.protocolStateRoot(_emptyRoots()), 0);
        address stranger = address(0x5EE);
        vm.deal(stranger, 1 ether);
        uint256 pool = WalletFacet(payable(diamond)).gasSubsidyPoolBalance();
        vm.txGasPrice(10 gwei);
        vm.prank(stranger);
        EntitlementFacet(diamond).publishEntitlementRoots(1, _emptyRoots());
        assertEq(stranger.balance, 1 ether, "only the node key is refunded");
        assertEq(WalletFacet(payable(diamond)).gasSubsidyPoolBalance(), pool);
    }

    function test_gasRefund_rootsToo() public {
        _setCap(100 gwei);
        _settle(1, LibEntitlement.protocolStateRoot(_emptyRoots()), 0);
        vm.txGasPrice(10 gwei);
        uint256 before = keeper.balance;
        vm.prank(keeper);
        EntitlementFacet(diamond).publishEntitlementRoots(1, _emptyRoots());
        assertGt(keeper.balance, before, "publishing roots is a node duty");
    }

    function test_gasRefund_emptyPoolNeverBlocksSettlement() public {
        _setCap(100 gwei);
        _submitAs(keeper, 1, 10 gwei);
        // Drain what is left by settling until the pool cannot pay.
        uint256 left = WalletFacet(payable(diamond)).gasSubsidyPoolBalance();
        vm.deal(diamond, address(diamond).balance - left); // the pool's ETH is gone
        // Accounting still says `left`; the transfer fails and settlement goes on.
        vm.recordLogs();
        (, uint256 refund) = _submitAs(keeper, 2, 10 gwei);
        assertTrue(SettlementFacet(diamond).epochSettled(2), "settled without a refund");
        assertEq(refund, 0);
        (, uint256 price, uint256 amount) = _refundFailed();
        assertEq(price, 10 gwei);
        assertGt(amount, 0, "the transfer failed");
        assertEq(WalletFacet(payable(diamond)).gasSubsidyPoolBalance(), left, "the pool keeps it");
    }

    /// An empty pool skips the refund and says so.
    function test_gasRefund_emptyPoolIsLogged() public {
        _setCap(100 gwei);
        WalletFacet(payable(diamond)).reimburseFromSubsidy(payable(keeper), 1 ether); // the node key, the only payee
        vm.recordLogs();
        (, uint256 refund) = _submitAs(keeper, 1, 10 gwei);
        assertEq(refund, 0);
        (uint256 gasUsed, uint256 price, uint256 amount) = _refundFailed();
        assertGt(gasUsed, 0);
        assertEq(price, 10 gwei);
        assertEq(amount, 0, "the pool is empty");
    }

    /// The one GasRefundFailed(keeper, …) in the recorded logs.
    function _refundFailed() internal returns (uint256 gasUsed, uint256 price, uint256 amount) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 n;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics[0] != LibGasRefund.GasRefundFailed.selector) continue;
            assertEq(logs[i].topics[1], bytes32(uint256(uint160(keeper))));
            (gasUsed, price, amount) = abi.decode(logs[i].data, (uint256, uint256, uint256));
            n++;
        }
        assertEq(n, 1, "one GasRefundFailed");
    }

    function test_gasRefund_neverExceedsTheNetCost_submitEpoch() public {
        _setCap(100 gwei);
        vm.cool(diamond);
        vm.startStateDiffRecording();
        (, uint256 refund) = _submitAs(keeper, 1, 10 gwei);
        uint256 cost = _netCost(10 gwei);
        emit log_named_uint("refund (wei)", refund);
        emit log_named_uint("net cost (wei)", cost);
        assertGt(refund, 0);
        assertLe(refund, cost, "refund exceeds what settling cost the node key");
    }

    /// A high gas limit earns nothing: the 1/64 a delegatecall holds back is not gas used.
    function test_gasRefund_neverExceedsTheNetCost_activateLedger() public {
        _setCap(100 gwei);
        _setDelay(1 hours);
        _settle(1, LibEntitlement.protocolStateRoot(_emptyRoots()), 0);
        vm.warp(vm.getBlockTimestamp() + 1 days);
        vm.txGasPrice(10 gwei);
        vm.cool(diamond);
        uint256 before = keeper.balance;
        vm.startStateDiffRecording();
        vm.prank(keeper);
        LedgerFacet(diamond).activateLedger{gas: 15_000_000}(1);
        uint256 cost = _netCost(10 gwei);
        uint256 refund = keeper.balance - before;
        assertGt(refund, 0);
        assertLe(refund, cost, "refund exceeds what activating cost the node key");
    }

    function test_gasRefund_onlyTheOwnerSetsTheCap() public {
        vm.prank(address(0xBAD));
        vm.expectRevert();
        WalletFacet(payable(diamond)).setGasRefundMaxPrice(1000 gwei);
    }

    function _setOverhead(uint256 o) internal {
        WalletFacet(payable(diamond)).setGasRefundOverhead(o);
    }

    /// Settles epoch 1 from cold storage at 10 gwei and returns the refund. A
    /// set value takes a different branch in overhead(), a few gas apart.
    function _coldRefund() internal returns (uint256 refund) {
        vm.cool(diamond);
        (, refund) = _submitAs(keeper, 1, 10 gwei);
    }

    function test_gasRefundOverhead_defaultsUntilSet() public view {
        assertEq(WalletFacet(payable(diamond)).gasRefundOverhead(), 36_000);
    }

    function test_gasRefundOverhead_changesTheRefundByTheDifference() public {
        _setCap(100 gwei);
        uint256 snap = vm.snapshotState();
        uint256 base = _coldRefund();
        vm.revertToState(snap);
        _setOverhead(15_416);
        assertApproxEqAbs(base - _coldRefund(), (36_000 - 15_416) * 10 gwei, 100 * 10 gwei, "base cost lowered");
    }

    function test_gasRefundOverhead_ownerOnlyAndBounded() public {
        vm.prank(address(0xBAD));
        vm.expectRevert("not the owner");
        WalletFacet(payable(diamond)).setGasRefundOverhead(20_000);

        vm.expectRevert("overhead out of bounds");
        WalletFacet(payable(diamond)).setGasRefundOverhead(9_999);
        vm.expectRevert("overhead out of bounds");
        WalletFacet(payable(diamond)).setGasRefundOverhead(37_001);

        WalletFacet(payable(diamond)).setGasRefundOverhead(20_000);
        assertEq(WalletFacet(payable(diamond)).gasRefundOverhead(), 20_000);
    }

    /// At the highest overhead the owner can set, a refund still stays at or
    /// under what settling cost the node key.
    function test_gasRefundOverhead_maxStillNeverExceedsTheNetCost() public {
        _setCap(100 gwei);
        _setOverhead(37_000);
        vm.cool(diamond);
        vm.startStateDiffRecording();
        (, uint256 refund) = _submitAs(keeper, 1, 10 gwei);
        uint256 cost = _netCost(10 gwei);
        assertLe(refund, cost, "refund exceeds what settling cost the node key");
    }
}
