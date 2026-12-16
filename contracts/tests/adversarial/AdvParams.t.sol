// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./AdvEconBase.sol";

/// Wrong or pushed parameters: owner mistakes inside its powers, bound
/// bypasses, the node key as volume oracle and refund recipient.
contract AdvParamsTest is AdvEconBase {
    function _params() internal pure returns (LibParams.Params memory p) {
        p.withdrawBlocks = 2;
        p.withdrawFallback = 7 days;
        p.jobCancelDelay = 1 hours;
        p.jobCallbackGas = 500_000;
        p.unbondPeriod = 21 days;
        p.minerMinPriceUsdc = 10_000;
        p.validatorBps = 2000;
        p.evaluatorBps = 4000;
        p.adapterBps = 3750;
    }

    function _agent(address who, uint256 amount) internal {
        usdc.mint(who, amount);
        vm.prank(who);
        usdc.approve(diamond, type(uint256).max);
    }

    function _noData() internal pure returns (OnChainData memory d) {}

    /// Each bounded setter refuses a value past its default bound.
    function test_boundsStopAMistakenValue() public {
        vm.startPrank(owner);
        uint256[4] memory t = [uint256(1000), 10000, 100000, 1000000];
        uint256[4] memory m = [uint256(15000), 25000, 50000, 100_001];
        vm.expectRevert(bytes("multiplier above the bound"));
        PricingFacet(diamond).setDemandTiers(t, m);
        vm.expectRevert(bytes("job price above the bound"));
        JobFacet(diamond).setJobBasePrice(100 * USDC + 1);
        vm.expectRevert(bytes("max gas price above the bound"));
        WalletFacet(payable(diamond)).setGasRefundMaxPrice(1_000 gwei + 1);
        LibParams.Params memory p = _params();
        (p.validatorBps, p.evaluatorBps) = (4000, 4001);
        vm.expectRevert(bytes("miner share below the bound"));
        AdminFacet(diamond).setProtocolParams(p);
        vm.stopPrank();
    }

    /// Info F4: the bounds stop mistakes, not the owner key. Two owner calls
    /// (setParamBounds, then the setter) put a 1,000x tier in force; a plain
    /// createJob then pays 1,000x up to the agent's allowance. createJobCapped
    /// protects an agent that sets a cap.
    function test_F4_boundsDoNotStopTheOwnerKey() public {
        vm.startPrank(owner);
        AdminFacet(diamond).setParamBounds(10_000_000, 1_000 gwei, 100 * USDC, 2_000);
        uint256[4] memory t = [uint256(1), 10, 100, 1000];
        uint256[4] memory m = [uint256(10_000_000), 10_000_000, 10_000_000, 10_000_000];
        PricingFacet(diamond).setDemandTiers(t, m);
        vm.stopPrank();
        vm.prank(node);
        bytes32[] memory ids = new bytes32[](1);
        ids[0] = fxId;
        uint256[] memory vols = new uint256[](1);
        vols[0] = 5;
        PricingFacet(diamond).setIntentVolumes(ids, vols);

        _agent(victim, 2_000 * USDC);
        vm.prank(victim);
        vm.expectRevert(bytes("job price above maxBudget"));
        JobFacet(diamond).createJobCapped(fxId, _noData(), address(0), 2 * USDC);
        uint256 before = usdc.balanceOf(victim);
        vm.prank(victim);
        JobFacet(diamond).createJob(fxId, _noData(), address(0));
        assertEq(before - usdc.balanceOf(victim), 1_000 * USDC, "1 USDC job charged 1,000 USDC");
    }

    /// Known M4, now bounded: the node key moves an intent to the top tier
    /// between an agent's quote and inclusion; the most it adds is the 10x
    /// bound, and a capped job refuses it.
    function test_volumeFrontRunIsBoundedTo10x() public {
        _agent(victim, 100 * USDC);
        bytes32[] memory ids = new bytes32[](1);
        ids[0] = fxId;
        uint256[] memory vols = new uint256[](1);
        vols[0] = type(uint128).max;
        vm.prank(node);
        PricingFacet(diamond).setIntentVolumes(ids, vols);
        vm.prank(victim);
        vm.expectRevert(bytes("job price above maxBudget"));
        JobFacet(diamond).createJobAndPay(fxId, _noData(), address(0), 1 * USDC);
        uint256 before = usdc.balanceOf(victim);
        vm.prank(victim);
        JobFacet(diamond).createJob(fxId, _noData(), address(0));
        assertEq(before - usdc.balanceOf(victim), 10 * USDC);
    }

    /// Info F5 (owner): the split is read at activation, so a change after a
    /// root is accepted (and checked by the watcher) re-splits its revenue:
    /// here the Treasury's 20% becomes 40% and the miners' 40% becomes 20%.
    function test_F5_splitChangeAppliesToAcceptedRevenue() public {
        _deposit(victim, 100 * USDC);
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        _activateAt(s1);
        (uint64 s2,) = _submit(_ls(_l(victim, 100 * USDC, 0)));
        LibParams.Params memory p = _params();
        (p.validatorBps, p.evaluatorBps) = (4000, 4000);
        vm.prank(owner);
        AdminFacet(diamond).setProtocolParams(p);
        _activateAt(s2);
        (uint256 mIn, uint256 eIn,) = _pools();
        assertEq(mIn, 20 * USDC);
        assertEq(eIn, 40 * USDC);
        assertEq(TreasuryFacet(diamond).protocolFeesOwed(), 40 * USDC);
    }

    /// Info F6 (owner): jobCancelDelay is read at cancel time. Raising it to
    /// 7 days locks budgets already funded for 7 days and stretches the
    /// 4,096-job ring block (outside audit A-M1) from 1 hour to 7 days.
    function test_F6_cancelDelayRaiseLocksFundedJobs() public {
        _agent(victim, 10 * USDC);
        vm.prank(victim);
        uint256 j = JobFacet(diamond).createJob(fxId, _noData(), address(0));
        LibParams.Params memory p = _params();
        p.jobCancelDelay = 7 days;
        vm.prank(owner);
        AdminFacet(diamond).setProtocolParams(p);
        vm.warp(_now() + 1 hours);
        vm.prank(victim);
        vm.expectRevert(bytes("job cancel lock"));
        JobFacet(diamond).cancelJob(j);
        vm.warp(_now() + 7 days);
        vm.prank(victim);
        JobFacet(diamond).cancelJob(j);
    }

    /// The owner cannot set spacing or a delay that lets the 16-root ring fill
    /// on mainnet, nor a veto window under 6 h.
    function test_spacingAndDelayKeepTheRingFit() public {
        vm.startPrank(owner);
        vm.expectRevert(bytes("ledger: delay above 15 block spacings"));
        SettlementFacet(diamond).setMinBlockSpacing(0);
        vm.expectRevert(bytes("spacing above 3 days"));
        SettlementFacet(diamond).setMinBlockSpacing(3 days + 1);
        vm.expectRevert(bytes("delay under 6 hours off the test chains"));
        EntitlementFacet(diamond).setEntitlementActivationDelay(6 hours - 1);
        vm.expectRevert(bytes("ledger: delay above 15 block spacings"));
        EntitlementFacet(diamond).setEntitlementActivationDelay(60 hours + 1);
        EntitlementFacet(diamond).setEntitlementActivationDelay(60 hours);
        vm.expectRevert(bytes("ledger: delay above 15 block spacings"));
        SettlementFacet(diamond).setMinBlockSpacing(4 hours - 1);
        vm.stopPrank();
    }

    /// The node key's refund is paid at min(gas price, cap), never above.
    function test_refundIgnoresAHugeGasPrice() public {
        vm.deal(address(this), 10 ether);
        WalletFacet(payable(diamond)).fundGasSubsidyPool{value: 10 ether}();
        vm.prank(owner);
        WalletFacet(payable(diamond)).setGasRefundMaxPrice(50 gwei);
        vm.warp(_now() + 4 hours);
        LibLedger.Header memory h;
        h.cutoff = uint32(_now());
        vm.txGasPrice(100_000 gwei);
        uint256 before = node.balance;
        vm.prank(node, node);
        SettlementFacet(diamond).submitEpoch(++epochN, bytes32(0), "", 0, 0, h);
        uint256 got = node.balance - before;
        assertGt(got, 0);
        assertEq(got % 50 gwei, 0, "paid at the 50 gwei cap");
        assertLe(got, 1_000_000 * 50 gwei);
    }

    /// The owner cannot switch the settlement token while USDC is owed, nor
    /// rescue it with the bounded rescue.
    function test_tokenSwapAndRescueRefusedWhileOwed() public {
        _deposit(victim, 100 * USDC);
        SimpleERC20 other = new SimpleERC20("X", "X", 6);
        vm.startPrank(owner);
        vm.expectRevert(bytes("USDC owed: the token cannot change"));
        LedgerFacet(diamond).setUSDCToken(address(other));
        vm.expectRevert(bytes("rescue: not the settlement token"));
        TreasuryFacet(diamond).rescueERC20(address(usdc), owner, 1);
        vm.stopPrank();
    }
}
