// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";
import "../evm/test/JobConsumers.sol";
import "../evm/libraries/LibCallbackFee.sol";

contract RevertingCallback is ISubnetReceiverContract {
    function subnetMessage(uint256, bool, OnChainData calldata, string calldata) external pure override {
        revert("boom");
    }
}

contract CallbackFeeTest is FlywheelFixture {
    bytes32 internal constant WEATHER = keccak256("WEATHER_CHECK");
    uint256 internal constant PRICE = 1 * USDC;
    uint256 internal constant FEE = 10_000; // $0.01 USDC

    WeatherReceiver internal okCallback;
    RevertingCallback internal badCallback;

    function setUp() public override {
        super.setUp();
        JobFacet(diamond).setJobBasePrice(PRICE);
        okCallback = new WeatherReceiver(diamond);
        badCallback = new RevertingCallback();
        _fundWallet(10 * USDC);
    }

    function _city() internal pure returns (OnChainData memory p) {
        p.strings = new string[](1);
        p.strings[0] = "London";
    }

    function _answer() internal pure returns (OnChainData memory a) {
        a.strings = new string[](1);
        a.strings[0] = "London";
        a.integers = new uint256[](1);
        a.integers[0] = 12;
    }

    function _oneMiner() internal pure returns (uint256[] memory m) {
        m = new uint256[](1);
        m[0] = REG_A;
    }

    function test_setCallbackFeeBoundsAndOwner() public {
        assertEq(JobFacet(diamond).callbackFee(), 0, "default off");

        vm.prank(agent);
        vm.expectRevert();
        JobFacet(diamond).setCallbackFee(FEE);

        vm.expectRevert("callback fee above max");
        JobFacet(diamond).setCallbackFee(1_000_001);

        JobFacet(diamond).setCallbackFee(FEE);
        assertEq(JobFacet(diamond).callbackFee(), FEE);
    }

    function test_feePaidToOracleWhenCallbackRuns() public {
        JobFacet(diamond).setCallbackFee(FEE);
        uint256 before = usdc.balanceOf(agent);

        vm.prank(agent);
        uint256 jobId = JobFacet(diamond).createJob(WEATHER, _city(), address(okCallback));
        assertEq(usdc.balanceOf(agent), before - PRICE - FEE);
        assertEq(JobFacet(diamond).callbackFeeOf(jobId), FEE);
        assertEq(JobFacet(diamond).totalJobBudget(), PRICE + FEE);

        vm.prank(keeper);
        JobFacet(diamond).resolveJob(jobId, keccak256("out"), _oneMiner(), hex"", 0, _answer());

        assertEq(JobFacet(diamond).callbackFeeOf(jobId), 0);
        assertEq(JobFacet(diamond).totalJobBudget(), 0);
        assertEq(_deposited(keeper), FEE, "oracle reimbursed");
        assertEq(_deposited(agent), 0, "agent not refunded when callback ran");
    }

    function test_noCallbackTakesNoFee() public {
        JobFacet(diamond).setCallbackFee(FEE);
        uint256 before = usdc.balanceOf(agent);

        vm.prank(agent);
        uint256 jobId = JobFacet(diamond).createJob(WEATHER, _city(), address(0));
        assertEq(usdc.balanceOf(agent), before - PRICE);
        assertEq(JobFacet(diamond).callbackFeeOf(jobId), 0);
        assertEq(JobFacet(diamond).totalJobBudget(), PRICE);
    }

    function test_revertingCallbackRefundsFeeToAgent() public {
        JobFacet(diamond).setCallbackFee(FEE);
        vm.prank(agent);
        uint256 jobId = JobFacet(diamond).createJob(WEATHER, _city(), address(badCallback));

        vm.prank(keeper);
        JobFacet(diamond).resolveJob(jobId, keccak256("out"), _oneMiner(), hex"", 0, _answer());

        assertEq(JobFacet(diamond).totalJobBudget(), 0);
        assertEq(_deposited(keeper), 0, "oracle not paid when callback reverted");
        assertEq(_deposited(agent), FEE, "fee refunded to agent");
    }

    function test_cancelRefundsFeeToAgent() public {
        JobFacet(diamond).setCallbackFee(FEE);
        vm.prank(agent);
        uint256 jobId = JobFacet(diamond).createJob(WEATHER, _city(), address(okCallback));

        vm.warp(vm.getBlockTimestamp() + 1 hours + 1);
        vm.prank(agent);
        JobFacet(diamond).cancelJob(jobId);

        assertEq(JobFacet(diamond).totalJobBudget(), 0);
        assertEq(_deposited(agent), PRICE + FEE);
        assertEq(JobFacet(diamond).callbackFeeOf(jobId), 0);
    }

    function test_failPaysOracleIfCallbackRunsElseRefundsAgent() public {
        JobFacet(diamond).setCallbackFee(FEE);

        vm.prank(agent);
        uint256 jobOk = JobFacet(diamond).createJob(WEATHER, _city(), address(okCallback));
        vm.prank(keeper);
        JobFacet(diamond).failJob(jobOk, 1, hex"", 0);
        assertEq(_deposited(keeper), FEE);
        assertEq(_deposited(agent), PRICE);

        vm.prank(agent);
        uint256 jobBad = JobFacet(diamond).createJob(WEATHER, _city(), address(badCallback));
        vm.prank(keeper);
        JobFacet(diamond).failJob(jobBad, 1, hex"", 0);
        assertEq(_deposited(keeper), FEE);
        assertEq(_deposited(agent), PRICE + PRICE + FEE);
        assertEq(JobFacet(diamond).totalJobBudget(), 0);
    }
}
