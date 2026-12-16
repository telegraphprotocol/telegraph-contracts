// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "./FlywheelFixture.sol";
import "../evm/libraries/LibParams.sol";
import "../evm/interfaces/OnChainData.sol";

/// The USDC-only money path through a real diamond: what is collected, how it
/// splits, what the roots may commit, what claims pay, and what stays reserved.
contract UsdcRevenueTest is FlywheelFixture {
    uint256 internal constant PRICE = 5 * USDC;

    function setUp() public override {
        super.setUp();
        JobFacet(diamond).setJobBasePrice(PRICE);
    }

    function _pools() internal view returns (uint256 minerIn, uint256 evaluatorIn, uint256 unclaimed) {
        return RevenueFacet(diamond).revenuePools();
    }

    function _fees() internal view returns (uint256) {
        return TreasuryFacet(diamond).protocolFeesOwed();
    }

    function _obligations() internal view returns (uint256) {
        return TreasuryFacet(diamond).obligations(address(usdc));
    }

    /// Settles `epochId` committing `r`, then proposes the roots (delay 0: live).
    function _settleAndPublish(uint256 epochId, LibEntitlement.Roots memory r, uint256 gross) internal {
        _settle(epochId, LibEntitlement.protocolStateRoot(r), gross);
        EntitlementFacet(diamond).publishEntitlementRoots(epochId, r);
    }

    function _job() internal returns (uint256 jobId) {
        OnChainData memory none;
        vm.prank(agent);
        jobId = JobFacet(diamond).createJob(keccak256("WEATHER_CHECK"), none, address(0));
    }

    function _resolve(uint256 jobId) internal {
        OnChainData memory none;
        vm.prank(keeper);
        JobFacet(diamond).transitionToTerminal(jobId, keccak256("answer"), payoutA, hex"", 0, none);
    }

    function _minerRoots(uint256 total) internal pure returns (LibEntitlement.Roots memory r) {
        r.minerRoot = LibEntitlement.minerLeaf(REG_A, total);
        r.minerTotal = total;
    }

    function _evaluatorRoots(uint256 total) internal view returns (LibEntitlement.Roots memory r) {
        r.evaluatorRoot = LibEntitlement.accountLeaf(evaluator, total);
        r.evaluatorTotal = total;
    }

    // ── The split ────────────────────────────────────────────────────────────

    function test_split_fortyFortyTwenty() public {
        _deposit(100 * USDC);
        _settle(1, bytes32(uint256(1)), 100 * USDC);
        (uint256 m, uint256 e, uint256 u) = _pools();
        assertEq(m, 40 * USDC, "miners 40%");
        assertEq(e, 40 * USDC, "evaluators 40%");
        assertEq(u, 80 * USDC, "both reserved until claimed");
        assertEq(_fees(), 20 * USDC, "validator 20%");
        assertEq(SettlementFacet(diamond).epochNetUSDC(1), 100 * USDC, "no fee off the top");
        assertEq(RevenueFacet(diamond).periodCount(), 1);
        (uint256 epochId, uint256 usdcIn, uint256 toM, uint256 toE) = RevenueFacet(diamond).periodAt(0);
        assertEq(epochId, 1);
        assertEq(usdcIn, 100 * USDC);
        assertEq(toM, 40 * USDC);
        assertEq(toE, 40 * USDC);
    }

    /// Whatever the amount, the shares sum to it exactly and dust goes to the validator.
    function testFuzz_split_exact(uint64 amount) public {
        vm.assume(amount > 0);
        _deposit(amount);
        _settle(1, bytes32(uint256(1)), amount);
        (uint256 m, uint256 e,) = _pools();
        assertEq(m + e + _fees(), amount, "nothing lost or created");
        assertEq(m, uint256(amount) * 4000 / 10000);
        assertEq(e, uint256(amount) * 4000 / 10000);
    }

    function test_split_followsTheParams() public {
        LibParams.Params memory p = LibParams.defaults();
        p.validatorBps = 1000;
        p.evaluatorBps = 3000;
        bytes4[] memory sel = new bytes4[](1);
        sel[0] = AdminFacet.setProtocolParams.selector;
        IDiamondCut.FacetCut[] memory cut = new IDiamondCut.FacetCut[](1);
        cut[0] = IDiamondCut.FacetCut(address(new AdminFacet()), IDiamondCut.FacetCutAction.Add, sel);
        IDiamondCut(diamond).diamondCut(cut, address(0), "");
        AdminFacet(diamond).setProtocolParams(p);

        _deposit(100 * USDC);
        _settle(1, bytes32(uint256(1)), 100 * USDC);
        (uint256 m, uint256 e,) = _pools();
        assertEq(m, 60 * USDC);
        assertEq(e, 30 * USDC);
        assertEq(_fees(), 10 * USDC);
    }

    function test_split_nothingCollectedNoPeriod() public {
        _settle(1, bytes32(uint256(1)), 0);
        assertEq(RevenueFacet(diamond).periodCount(), 0);
    }

    // ── Jobs ─────────────────────────────────────────────────────────────────

    function test_job_budgetJoinsTheNextSplitWithNoFee() public {
        _fundWallet(10 * USDC);
        uint256 id = _job();
        assertEq(_fees(), 0);
        _resolve(id);
        assertEq(_fees(), 0, "no fee at completion");
        assertEq(RevenueFacet(diamond).pendingJobUSDC(), PRICE, "the whole price waits for the period");

        _settle(1, bytes32(uint256(1)), 0);
        assertEq(RevenueFacet(diamond).pendingJobUSDC(), 0);
        (uint256 m, uint256 e,) = _pools();
        assertEq(m, 2 * USDC);
        assertEq(e, 2 * USDC);
        assertEq(_fees(), 1 * USDC);
        RevenueFacet.PeriodJob[] memory jobs = RevenueFacet(diamond).periodJobs(1);
        assertEq(jobs.length, 1);
        assertEq(jobs[0].jobId, id);
        assertEq(jobs[0].miner, payoutA);
        assertEq(jobs[0].usdc, PRICE);
    }

    function test_job_cancelRefundsInFull() public {
        _fundWallet(10 * USDC);
        uint256 id = _job();
        vm.warp(block.timestamp + 1 hours);
        vm.prank(agent);
        JobFacet(diamond).cancelJob(id);
        assertEq(_deposited(agent), PRICE, "the whole price back, to the ledger");
        assertEq(_fees(), 0);
        assertEq(_obligations(), PRICE);
    }

    function test_job_failureRefundsInFull() public {
        _fundWallet(10 * USDC);
        uint256 id = _job();
        vm.prank(keeper);
        JobFacet(diamond).failJob(id, 1, hex"", 0);
        assertEq(_deposited(agent), PRICE, "the whole price back, to the ledger");
        assertEq(_fees(), 0);
    }

    // ── Payout limits ────────────────────────────────────────────────────────

    function test_roots_minerTotalCappedByCollected() public {
        _deposit(100 * USDC);
        LibEntitlement.Roots memory r = _minerRoots(40 * USDC + 1);
        _settle(1, LibEntitlement.protocolStateRoot(r), 100 * USDC);
        vm.expectRevert("miner total exceeds collected USDC");
        EntitlementFacet(diamond).publishEntitlementRoots(1, r);

        r.minerTotal = 40 * USDC;
        _settle(2, LibEntitlement.protocolStateRoot(r), 0);
        EntitlementFacet(diamond).publishEntitlementRoots(2, r);
    }

    function test_roots_evaluatorTotalCappedByCollected() public {
        _deposit(100 * USDC);
        LibEntitlement.Roots memory r = _evaluatorRoots(40 * USDC + 1);
        _settle(1, LibEntitlement.protocolStateRoot(r), 100 * USDC);
        vm.expectRevert("evaluator total exceeds collected USDC");
        EntitlementFacet(diamond).publishEntitlementRoots(1, r);
    }

    /// The Treasury share counts against the same limit: a root cannot pay the
    /// whole pool out and also move it to the Treasury.
    function test_roots_treasuryShareCountsAgainstTheLimit() public {
        _deposit(100 * USDC);
        LibEntitlement.Roots memory r = _minerRoots(40 * USDC);
        r.minerToTreasury = 1;
        _settle(1, LibEntitlement.protocolStateRoot(r), 100 * USDC);
        vm.expectRevert("miner total exceeds collected USDC");
        EntitlementFacet(diamond).publishEntitlementRoots(1, r);
    }

    /// One class's money cannot pay another class.
    function test_roots_classesDoNotShare() public {
        _deposit(100 * USDC);
        LibEntitlement.Roots memory r = _minerRoots(80 * USDC); // the sum of both pools
        _settle(1, LibEntitlement.protocolStateRoot(r), 100 * USDC);
        vm.expectRevert("miner total exceeds collected USDC");
        EntitlementFacet(diamond).publishEntitlementRoots(1, r);
    }

    function test_roots_totalsNeverFall() public {
        _deposit(100 * USDC);
        _settleAndPublish(1, _minerRoots(10 * USDC), 100 * USDC);
        LibEntitlement.Roots memory lower = _minerRoots(9 * USDC);
        _settle(2, LibEntitlement.protocolStateRoot(lower), 0);
        vm.expectRevert("entitlement total decreased");
        EntitlementFacet(diamond).publishEntitlementRoots(2, lower);
    }

    function test_roots_mustBeTheSettledPreimage() public {
        _deposit(100 * USDC);
        _settle(1, LibEntitlement.protocolStateRoot(_minerRoots(10 * USDC)), 100 * USDC);
        vm.expectRevert("roots do not match the settled Protocol_State_Root");
        EntitlementFacet(diamond).publishEntitlementRoots(1, _minerRoots(11 * USDC));
    }

    function test_roots_unownedShareMovesToTheTreasuryOnce() public {
        _deposit(100 * USDC);
        LibEntitlement.Roots memory r = _emptyRoots();
        r.minerToTreasury = 3 * USDC;
        r.evaluatorToTreasury = 7 * USDC;
        _settleAndPublish(1, r, 100 * USDC);
        assertEq(_fees(), 30 * USDC, "20 + 3 + 7");
        (,, uint256 u) = _pools();
        assertEq(u, 70 * USDC);

        // The next root repeats the lifetime figure: nothing moves twice.
        _settleAndPublish(2, r, 0);
        assertEq(_fees(), 30 * USDC);
    }

    // ── Claims ───────────────────────────────────────────────────────────────

    function test_claim_minerPaysUsdcToThePayoutAddress() public {
        _deposit(100 * USDC);
        _settleAndPublish(1, _minerRoots(10 * USDC), 100 * USDC);
        bytes32[] memory proof;
        uint256 paid = EntitlementFacet(diamond).claimMinerEntitlement(REG_A, 10 * USDC, proof);
        assertEq(paid, 10 * USDC);
        assertEq(usdc.balanceOf(payoutA), 10 * USDC);
        (,, uint256 u) = _pools();
        assertEq(u, 70 * USDC);
        (uint256 claimedM, uint256 claimedE) = EntitlementFacet(diamond).entitlementClaimed();
        assertEq(claimedM, 10 * USDC);
        assertEq(claimedE, 0);

        vm.expectRevert("nothing to claim");
        EntitlementFacet(diamond).claimMinerEntitlement(REG_A, 10 * USDC, proof);
    }

    /// Lifetime leaves: the second claim pays only the difference.
    function test_claim_paysOnlyTheNewAmount() public {
        _deposit(100 * USDC);
        bytes32[] memory proof;
        _settleAndPublish(1, _minerRoots(10 * USDC), 100 * USDC);
        EntitlementFacet(diamond).claimMinerEntitlement(REG_A, 10 * USDC, proof);
        _settleAndPublish(2, _minerRoots(25 * USDC), 0);
        assertEq(EntitlementFacet(diamond).claimMinerEntitlement(REG_A, 25 * USDC, proof), 15 * USDC);
        assertEq(usdc.balanceOf(payoutA), 25 * USDC);
    }

    function test_claim_evaluatorPaysUsdc() public {
        _deposit(100 * USDC);
        _settleAndPublish(1, _evaluatorRoots(5 * USDC), 100 * USDC);
        bytes32[] memory proof;
        assertEq(EntitlementFacet(diamond).claimEvaluatorEntitlement(evaluator, 5 * USDC, proof), 5 * USDC);
        assertEq(usdc.balanceOf(evaluator), 5 * USDC);
    }

    function test_claim_wrongLeafRefused() public {
        _deposit(100 * USDC);
        _settleAndPublish(1, _minerRoots(10 * USDC), 100 * USDC);
        bytes32[] memory proof;
        vm.expectRevert("invalid miner proof");
        EntitlementFacet(diamond).claimMinerEntitlement(REG_A, 11 * USDC, proof);
    }

    function test_validatorShare_claimedByTheTreasury() public {
        _deposit(100 * USDC);
        _settle(1, bytes32(uint256(1)), 100 * USDC);
        assertEq(TreasuryFacet(diamond).claimProtocolFees(), 20 * USDC);
        assertEq(usdc.balanceOf(treasury), 20 * USDC);
        assertEq(_fees(), 0);
    }

    // ── What stays reserved ──────────────────────────────────────────────────

    /// rescueERC20 can never reach escrow, job budgets, unclaimed pools or fees.
    function test_obligations_coverEveryone() public {
        _deposit(100 * USDC);
        _fundWallet(PRICE);
        uint256 id = _job(); // 5 locked in a job
        _settle(1, bytes32(uint256(1)), 50 * USDC); // 40 split to the pools, 10 to fees
        assertEq(_obligations(), usdc.balanceOf(diamond), "all of it is someone's");
        assertEq(TreasuryFacet(diamond).rescuableBalance(address(usdc)), 0);

        _resolve(id);
        assertEq(_obligations(), usdc.balanceOf(diamond), "after a job completes");
        _settle(2, bytes32(uint256(2)), 0);
        assertEq(_obligations(), usdc.balanceOf(diamond), "after it folds");

        // USDC nobody is owed reads as rescuable, but the settlement token is
        // never rescued: unbooked x402 money looks the same (scan 2026-11-23 #47).
        usdc.mint(diamond, 7 * USDC);
        assertEq(TreasuryFacet(diamond).rescuableBalance(address(usdc)), 7 * USDC);
        vm.expectRevert("rescue: not the settlement token");
        TreasuryFacet(diamond).rescueERC20(address(usdc), address(this), 7 * USDC);
    }

    /// Through a full cycle the diamond always holds exactly what it owes.
    function testFuzz_obligations_matchTheBalance(uint32 amount, uint32 claimed, uint32 toTreasury) public {
        uint256 gross = uint256(amount) + 10;
        _deposit(gross);
        _settle(1, bytes32(uint256(1)), gross);
        (uint256 minerIn,,) = _pools();
        uint256 c = bound(claimed, 1, minerIn);
        uint256 t = bound(toTreasury, 0, minerIn - c);
        LibEntitlement.Roots memory r = _minerRoots(c);
        r.minerToTreasury = t;
        _settleAndPublish(2, r, 0);
        bytes32[] memory proof;
        EntitlementFacet(diamond).claimMinerEntitlement(REG_A, c, proof);
        assertEq(_obligations(), usdc.balanceOf(diamond));
        TreasuryFacet(diamond).claimProtocolFees();
        assertEq(_obligations(), usdc.balanceOf(diamond));
    }

    // ── x402 receipts booked as one number ───────────────────────────────────

    function _settleBook(uint256 epochId, uint256 booked, uint256 fromAgent) internal {
        _settleBookWith(epochId, booked, agent, fromAgent);
    }

    /// A root booking `booked` of x402 and charging `who` `fromWho`.
    function _settleBookWith(uint256 epochId, uint256 booked, address who, uint256 fromWho) internal {
        LibLedger.Header memory h = fromWho == 0 ? _emptyHeader() : _oneLeafHeader(who, uint64(fromWho), 0);
        h.x402Booked = uint64(booked);
        vm.prank(keeper);
        SettlementFacet(diamond).submitEpoch(epochId, bytes32(epochId), hex"", 0, booked + fromWho, h);
    }

    function test_x402Book_splitsWhatArrived() public {
        usdc.mint(diamond, 10 * USDC); // the facilitator settled payments to the diamond
        _settleBook(1, 10 * USDC, 0);
        assertEq(SettlementFacet(diamond).epochNetUSDC(1), 10 * USDC);
        (uint256 m, uint256 e,) = _pools();
        assertEq(m, 4 * USDC);
        assertEq(e, 4 * USDC);
        assertEq(_fees(), 2 * USDC);
        assertEq(_obligations(), usdc.balanceOf(diamond));
    }

    /// A stolen key cannot book more than really arrived.
    function test_x402Book_cannotExceedWhatArrived() public {
        usdc.mint(diamond, 3 * USDC);
        _settleBook(1, 100 * USDC, 0);
        assertEq(SettlementFacet(diamond).epochNetUSDC(1), 3 * USDC);
        assertEq(_obligations(), usdc.balanceOf(diamond));
    }

    /// Nor can it book anyone's escrow: that USDC is owed.
    function test_x402Book_cannotTouchEscrow() public {
        _deposit(100 * USDC);
        _settleBook(1, 50 * USDC, 0);
        assertEq(SettlementFacet(diamond).epochNetUSDC(1), 0);
        assertEq(_deposited(agent), 100 * USDC);
        assertEq(_obligations(), usdc.balanceOf(diamond));
    }

    /// USDC the same root charges is not free: counted twice, the split would
    /// promise more than the diamond holds. Free USDC is read before the switch.
    function test_x402Book_doesNotCountThisBlocksDeductionsTwice() public {
        address low = address(0x401);
        usdc.mint(low, 100 * USDC);
        vm.startPrank(low);
        usdc.approve(diamond, 100 * USDC);
        LedgerFacet(diamond).depositUSDC(100 * USDC);
        vm.stopPrank();
        usdc.mint(diamond, 2 * USDC);
        _settleBookWith(1, 50 * USDC, low, 10 * USDC);
        assertEq(SettlementFacet(diamond).epochNetUSDC(1), 12 * USDC, "10 charged + the 2 that really arrived");
        assertEq(_obligations(), usdc.balanceOf(diamond));
    }

    // ── The veto window ──────────────────────────────────────────────────────

    /// Epoch 1's charge, split at once (test chain, delay 0). Roots can only
    /// commit revenue an activated ledger root has split, so they come after.
    function _collect() internal {
        _deposit(100 * USDC);
        _settle(1, bytes32(uint256(1)), 100 * USDC);
    }

    /// A diamond whose owner never set a delay still has one on a live chain.
    function test_delay_defaultsToSixHoursOffTheTestChains() public {
        _collect();
        vm.chainId(1);
        LibEntitlement.Roots memory r = _minerRoots(10 * USDC);
        _settle(2, LibEntitlement.protocolStateRoot(r), 0);
        EntitlementFacet(diamond).publishEntitlementRoots(2, r);
        (,, bool published) = EntitlementFacet(diamond).entitlementRoots();
        assertFalse(published, "not live at once");
        (,,, uint64 delay) = EntitlementFacet(diamond).entitlementProposal(2);
        assertEq(delay, 6 hours);

        vm.expectRevert("activation delay not over");
        EntitlementFacet(diamond).activateEntitlementRoots(2, r);
        vm.warp(block.timestamp + 6 hours);
        EntitlementFacet(diamond).activateEntitlementRoots(2, r);
        (,, published) = EntitlementFacet(diamond).entitlementRoots();
        assertTrue(published);
    }

    function test_delay_noClaimBeforeActivation() public {
        _collect();
        _setDelay(1 hours);
        LibEntitlement.Roots memory r = _minerRoots(10 * USDC);
        _settle(2, LibEntitlement.protocolStateRoot(r), 0);
        EntitlementFacet(diamond).publishEntitlementRoots(2, r);
        bytes32[] memory proof;
        vm.expectRevert("no entitlement roots published");
        EntitlementFacet(diamond).claimMinerEntitlement(REG_A, 10 * USDC, proof);
    }

    function test_veto_blocksActivation() public {
        _collect();
        _setDelay(1 hours);
        LibEntitlement.Roots memory r = _minerRoots(10 * USDC);
        _settle(2, LibEntitlement.protocolStateRoot(r), 0);
        EntitlementFacet(diamond).publishEntitlementRoots(2, r);
        EntitlementFacet(diamond).vetoEntitlementRoots(2);
        vm.warp(block.timestamp + 1 hours);
        vm.expectRevert("epoch roots vetoed");
        EntitlementFacet(diamond).activateEntitlementRoots(2, r);
    }

    function test_vetoThrough_blocksEveryEpochUpToTheSequence() public {
        _collect();
        _setDelay(1 hours);
        LibEntitlement.Roots memory r1 = _minerRoots(10 * USDC);
        LibEntitlement.Roots memory r2 = _minerRoots(20 * USDC);
        _settle(2, LibEntitlement.protocolStateRoot(r1), 0);
        _settle(3, LibEntitlement.protocolStateRoot(r2), 0);
        EntitlementFacet(diamond).publishEntitlementRoots(2, r1);
        EntitlementFacet(diamond).publishEntitlementRoots(3, r2);
        EntitlementFacet(diamond).vetoEntitlementRootsThrough(3);
        vm.warp(block.timestamp + 1 hours);
        vm.expectRevert("epoch roots vetoed");
        EntitlementFacet(diamond).activateEntitlementRoots(2, r1);
        vm.expectRevert("epoch roots vetoed");
        EntitlementFacet(diamond).activateEntitlementRoots(3, r2);
    }

    function test_roots_olderThanLiveRefused() public {
        _deposit(100 * USDC);
        LibEntitlement.Roots memory r1 = _minerRoots(10 * USDC);
        LibEntitlement.Roots memory r2 = _minerRoots(20 * USDC);
        _settle(1, LibEntitlement.protocolStateRoot(r1), 100 * USDC);
        _settle(2, LibEntitlement.protocolStateRoot(r2), 0);
        EntitlementFacet(diamond).publishEntitlementRoots(2, r2);
        vm.expectRevert("not newer than the published roots");
        EntitlementFacet(diamond).publishEntitlementRoots(1, r1);
    }
}
