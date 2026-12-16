// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";
import "../evm/test/JobConsumers.sol";

/// The ways a request reaches a job (Ahmed, 2026-10-22): a wallet directly, a
/// dapp from inside its own function, two at once in one transaction, each
/// paid from the caller's wallet in the call. Each checks real balances and
/// the request the node reads, which is the JobCreated event's params: the
/// node used to decode the transaction's calldata as a createJob call, so a
/// dapp's request reached the miner empty.
contract JobRequestsTest is FlywheelFixture {
    bytes32 internal constant WEATHER = keccak256("WEATHER_CHECK");
    bytes32 internal constant JOB_CREATED =
        keccak256("JobCreated(uint256,address,bytes32,address,uint256,(address[],uint256[],string[],bool[]),uint256,uint256)");
    uint256 internal constant PRICE = 1 * USDC;

    address internal wallet = address(0x3A11E7);
    WeatherReceiver internal callbackA;
    WeatherReceiver internal callbackB;
    InsuranceDapp internal dapp;

    function setUp() public override {
        super.setUp();
        JobFacet(diamond).setJobBasePrice(PRICE);
        callbackA = new WeatherReceiver(diamond);
        callbackB = new WeatherReceiver(diamond);
        dapp = new InsuranceDapp(diamond, address(usdc));
    }

    /// Audit M4: a price change is logged, so the watcher and indexers see it.
    function test_setJobBasePriceEmits() public {
        vm.expectEmit(address(diamond));
        emit JobFacet.JobBasePriceSet(2 * USDC);
        JobFacet(diamond).setJobBasePrice(2 * USDC);
    }

    function _city(string memory city) internal pure returns (OnChainData memory p) {
        p.strings = new string[](1);
        p.strings[0] = city;
    }

    function _answer(string memory city, uint256 rainMm) internal pure returns (OnChainData memory a) {
        a.strings = new string[](1);
        a.strings[0] = city;
        a.integers = new uint256[](1);
        a.integers[0] = rainMm;
    }

    function _resolve(uint256 jobId, OnChainData memory answer) internal {
        vm.prank(keeper);
        JobFacet(diamond).transitionToTerminal(jobId, keccak256(abi.encode(answer)), payoutA, hex"", 0, answer);
    }

    /// The city each JobCreated in the recorded logs asked about, by job id.
    function _requested(Vm.Log[] memory logs, uint256 jobId) internal pure returns (string memory city, uint256 n) {
        (city,, n) = _requestedFrom(logs, jobId);
    }

    /// ...and the miner registration it named (0: the ranked miners).
    function _requestedFrom(Vm.Log[] memory logs, uint256 jobId)
        internal
        pure
        returns (string memory city, uint256 miner, uint256 n)
    {
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics.length < 2 || logs[i].topics[0] != JOB_CREATED || uint256(logs[i].topics[1]) != jobId) {
                continue;
            }
            OnChainData memory params;
            (,, miner, params,,) = abi.decode(logs[i].data, (bytes32, address, uint256, OnChainData, uint256, uint256));
            city = params.strings[0];
            n++;
        }
    }

    // ── 1. A wallet asks directly, for a callback contract ──────────────────

    function test_walletAsksDirectly() public {
        usdc.mint(wallet, 10 * USDC);
        vm.startPrank(wallet);
        usdc.approve(diamond, 10 * USDC);
        vm.recordLogs();
        uint256 jobId = JobFacet(diamond).createJob(WEATHER, _city("London"), address(callbackA));
        vm.stopPrank();

        (string memory asked, uint256 n) = _requested(vm.getRecordedLogs(), jobId);
        assertEq(n, 1, "one JobCreated for the job");
        assertEq(asked, "London", "the event carries the request");
        assertEq(usdc.balanceOf(wallet), 9 * USDC, "wallet charged once");

        uint256 treasuryBefore = usdc.balanceOf(treasury);
        _resolve(jobId, _answer("London", 12));
        assertEq(callbackA.calls(), 1);
        assertEq(callbackA.lastJobId(), jobId);
        assertEq(callbackA.lastSender(), diamond, "the callback comes from the diamond");
        assertEq(callbackA.lastCity(), "London");
        assertEq(callbackA.lastValue(), 12);
        assertEq(usdc.balanceOf(treasury), treasuryBefore, "no fee");
        assertEq(RevenueFacet(diamond).pendingJobUSDC(), PRICE, "the whole price joins the next split");
    }

    // ── 2. A dapp asks inside its own function ──────────────────────────────

    function test_dappAsksInsideItsOwnFunction() public {
        usdc.mint(address(dapp), 10 * USDC);
        dapp.fund(10 * USDC);

        vm.recordLogs();
        vm.prank(wallet);
        uint256 jobId = dapp.checkWeather(7, "London");

        (string memory asked,) = _requested(vm.getRecordedLogs(), jobId);
        assertEq(asked, "London", "the event carries the dapp's request, whatever the outer call was");
        assertEq(usdc.balanceOf(address(dapp)), 9 * USDC, "the dapp's wallet is charged once");
        assertEq(usdc.balanceOf(wallet), 0, "the wallet pays nothing");
        (address agent_,, address cb,,,,,) = _job(jobId);
        assertEq(agent_, address(dapp));
        assertEq(cb, address(dapp));

        _resolve(jobId, _answer("London", 80));
        assertTrue(dapp.paidOut(7), "the dapp acted on the answer");
        assertEq(dapp.readingOf(7), 80);
        assertEq(dapp.cityOf(7), "London");
        assertFalse(dapp.paidOut(0), "and only for the policy that asked");

        vm.expectRevert(bytes("not telegraph"));
        dapp.subnetMessage(jobId, true, _answer("London", 80), "");
    }

    // ── 3. One transaction, two independent requests ────────────────────────

    function test_twoRequestsInOneTransaction() public {
        usdc.mint(address(dapp), 10 * USDC);
        dapp.fund(10 * USDC);

        vm.recordLogs();
        vm.prank(wallet);
        (uint256 london, uint256 karachi) = dapp.requestTwoCities(address(callbackA), address(callbackB));
        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertTrue(london != karachi, "two job ids");
        (string memory first,) = _requested(logs, london);
        (string memory second,) = _requested(logs, karachi);
        assertEq(first, "London", "each job's event carries its own request");
        assertEq(second, "Karachi");
        assertEq(usdc.balanceOf(address(dapp)), 8 * USDC, "two charges");

        // Answered in reverse order: each answer still reaches its own callback.
        _resolve(karachi, _answer("Karachi", 3));
        _resolve(london, _answer("London", 12));
        assertEq(callbackA.lastJobId(), london);
        assertEq(callbackA.lastCity(), "London");
        assertEq(callbackB.lastJobId(), karachi);
        assertEq(callbackB.lastCity(), "Karachi");
        assertEq(callbackA.calls() + callbackB.calls(), 2);
    }

    // ── 4. Paid in the call ────────────────────────────────────

    function test_walletPaysInTheCall() public {
        usdc.mint(wallet, 5 * USDC);
        vm.startPrank(wallet);
        usdc.approve(diamond, PRICE);
        vm.recordLogs();
        uint256 jobId = JobFacet(diamond).createJobAndPay(WEATHER, _city("London"), address(callbackA), PRICE);
        vm.stopPrank();

        (string memory asked,) = _requested(vm.getRecordedLogs(), jobId);
        assertEq(asked, "London");
        assertEq(usdc.balanceOf(wallet), 4 * USDC, "the price came from the wallet");
        assertEq(_deposited(wallet), 0, "escrow untouched");
        assertEq(JobFacet(diamond).totalJobBudget(), PRICE, "held for the job like any budget");

        _resolve(jobId, _answer("London", 12));
        assertEq(callbackA.lastCity(), "London");
        assertEq(JobFacet(diamond).totalJobBudget(), 0);
    }

    function test_dappTakesPaymentAndAsksInOneCall() public {
        usdc.mint(wallet, 5 * USDC);
        vm.prank(wallet);
        usdc.approve(address(dapp), PRICE);
        vm.prank(wallet);
        uint256 jobId = dapp.checkWeatherAndPay(3, "Karachi", PRICE);

        assertEq(usdc.balanceOf(wallet), 4 * USDC, "the user paid, in the one call");
        assertEq(_deposited(address(dapp)), 0, "nobody had to deposit first");
        _resolve(jobId, _answer("Karachi", 60));
        assertTrue(dapp.paidOut(3));
    }

    /// A dapp that takes a maximum from its user hands back what the job did
    /// not cost (review C-ponytail 7: the change used to stay in the dapp).
    function test_dappReturnsTheChange() public {
        usdc.mint(wallet, 5 * USDC);
        vm.prank(wallet);
        usdc.approve(address(dapp), 2 * PRICE);
        vm.prank(wallet);
        dapp.checkWeatherAndPay(3, "Karachi", 2 * PRICE);
        assertEq(usdc.balanceOf(wallet), 5 * USDC - PRICE, "the user paid the price, not the maximum");
        assertEq(usdc.balanceOf(address(dapp)), 0, "nothing left in the dapp");
    }

    /// A paused diamond can neither resolve nor fail a job, so it takes none
    /// (review C-ponytail 1).
    function test_noNewJobsWhilePaused() public {
        usdc.mint(wallet, 10 * USDC);
        vm.startPrank(wallet);
        usdc.approve(diamond, 10 * USDC);
        vm.stopPrank();
        SettlementFacet(diamond).setPaused(true);
        vm.startPrank(wallet);
        vm.expectRevert(bytes("paused"));
        JobFacet(diamond).createJob(WEATHER, _city("London"), address(0));
        vm.expectRevert(bytes("paused"));
        JobFacet(diamond).createJobAndPay(WEATHER, _city("London"), address(0), PRICE);
        vm.stopPrank();
        SettlementFacet(diamond).setPaused(false);
        vm.prank(wallet);
        JobFacet(diamond).createJob(WEATHER, _city("London"), address(0));
    }

    function test_payInTheCall_refusesAboveTheCapOrWithoutAllowance() public {
        usdc.mint(wallet, 5 * USDC);
        vm.startPrank(wallet);
        usdc.approve(diamond, 5 * USDC);
        vm.expectRevert(bytes("job price above maxBudget"));
        JobFacet(diamond).createJobAndPay(WEATHER, _city("London"), address(0), PRICE - 1);
        usdc.approve(diamond, PRICE - 1);
        vm.expectRevert();
        JobFacet(diamond).createJobAndPay(WEATHER, _city("London"), address(0), PRICE);
        vm.stopPrank();
        assertEq(usdc.balanceOf(wallet), 5 * USDC, "nothing taken");
    }

    /// A job paid in the call that nobody answers refunds like any job: into
    /// the caller's ledger escrow, in full.
    function test_payInTheCall_cancelRefundsIntoEscrow() public {
        usdc.mint(wallet, 5 * USDC);
        vm.startPrank(wallet);
        usdc.approve(diamond, PRICE);
        uint256 jobId = JobFacet(diamond).createJobAndPay(WEATHER, _city("London"), address(0), PRICE);
        vm.warp(block.timestamp + 1 hours);
        JobFacet(diamond).cancelJob(jobId);
        vm.stopPrank();
        assertEq(_deposited(wallet), PRICE);
        assertEq(TreasuryFacet(diamond).protocolFeesOwed(), 0, "no fee");
        assertEq(JobFacet(diamond).totalJobBudget(), 0);
    }

    // ── A job no miner could answer ─────────────────────────────────────────

    /// The quorum fails it (Ahmed, 2026-10-22): the agent is refunded at once,
    /// not after the cancel lock, in full, and its callback is told why.
    function test_failedJobRefundsAtOnceAndTellsTheCallback() public {
        usdc.mint(wallet, 10 * USDC);
        vm.startPrank(wallet);
        usdc.approve(diamond, 10 * USDC);
        uint256 jobId = JobFacet(diamond).createJob(WEATHER, _city("London"), address(callbackA));
        vm.stopPrank();

        vm.recordLogs();
        vm.prank(keeper);
        JobFacet(diamond).failJob(jobId, 1, hex"", 0);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertEq(_deposited(wallet), PRICE, "refunded at once, in full, to the ledger");
        assertEq(usdc.balanceOf(wallet), 10 * USDC - PRICE);
        assertEq(TreasuryFacet(diamond).protocolFeesOwed(), 0, "no fee");
        assertEq(JobFacet(diamond).totalJobBudget(), 0);
        assertEq(RevenueFacet(diamond).pendingJobUSDC(), 0, "no miner is paid");
        assertEq(callbackA.calls(), 1, "the callback is told");
        assertEq(callbackA.lastJobId(), jobId);
        assertFalse(callbackA.lastOk());
        assertEq(callbackA.lastError(), "no miner answered");

        bool emitted;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter == diamond && logs[i].topics[0] == keccak256("JobFailed(uint256,uint8)")) {
                assertEq(uint256(logs[i].topics[1]), jobId);
                assertEq(abi.decode(logs[i].data, (uint8)), 1);
                emitted = true;
            }
        }
        assertTrue(emitted, "JobFailed from the diamond");

        vm.prank(wallet);
        vm.expectRevert("not fundable");
        JobFacet(diamond).cancelJob(jobId);
    }

    /// Only the settlement sender can fail a job.
    function test_failJob_onlyTheSettlementSender() public {
        usdc.mint(wallet, 10 * USDC);
        vm.startPrank(wallet);
        usdc.approve(diamond, 10 * USDC);
        uint256 jobId = JobFacet(diamond).createJob(WEATHER, _city("London"), address(0));
        vm.expectRevert("not authorized to resolve job");
        JobFacet(diamond).failJob(jobId, 1, hex"", 0);
        vm.stopPrank();
    }

    // ── A direct call names a miner ─────────────────────────────────────────

    /// The node tries the named registration first; the contract only records
    /// it. The job is priced by the intent and never refused over the choice
    /// (Ahmed, 2026-10-22: never fail the job, fall back to the ranked miner).
    function test_directCallNamesTheMiner() public {
        _fundWallet(10 * USDC);
        vm.recordLogs();
        vm.prank(agent);
        uint256 jobId =
            JobFacet(diamond).createJobForMiner(WEATHER, REG_A, _city("London"), address(callbackA), PRICE, false);
        (string memory asked, uint256 miner,) = _requestedFrom(vm.getRecordedLogs(), jobId);
        assertEq(asked, "London");
        assertEq(miner, REG_A, "the event names the miner");
        assertEq(usdc.balanceOf(agent), 10 * USDC - PRICE, "priced like any job of the intent");

        vm.recordLogs();
        vm.prank(agent);
        uint256 ranked = JobFacet(diamond).createJob(WEATHER, _city("Karachi"), address(0));
        (, miner,) = _requestedFrom(vm.getRecordedLogs(), ranked);
        assertEq(miner, 0, "createJob names no miner");

        // An unknown registration is not refused: the node falls back.
        vm.prank(agent);
        JobFacet(diamond).createJobForMiner(WEATHER, 999_999, _city("Lima"), address(0), PRICE, false);
    }

    function test_directCallPaidInTheCall() public {
        usdc.mint(wallet, 5 * USDC);
        vm.startPrank(wallet);
        usdc.approve(diamond, PRICE);
        JobFacet(diamond).createJobForMiner(WEATHER, REG_B, _city("Tokyo"), address(0), PRICE, true);
        vm.stopPrank();
        assertEq(usdc.balanceOf(wallet), 4 * USDC, "paid from the wallet in the call");
        assertEq(_deposited(wallet), 0);
    }

    // ── Only canonical intents ──────────────────────────────────────────────

    /// A miner's registration id (or any id outside the canonical set) has no
    /// demand volume of its own, so it was priced at the 1.0x base whatever the
    /// intent's demand, and no node serves it by that id.
    function test_onlyCanonicalIntents() public {
        _fundWallet(10 * USDC);
        vm.startPrank(agent);
        vm.expectRevert(bytes("not a canonical intent"));
        JobFacet(diamond).createJob(keccak256("NOT_AN_INTENT"), _city("London"), address(0));
        vm.expectRevert(bytes("not a canonical intent"));
        JobFacet(diamond).createJob(bytes32(uint256(0x5e5e)), _city("London"), address(0));
        vm.expectRevert(bytes("not a canonical intent"));
        JobFacet(diamond).createJobAndPay(keccak256("weather_check"), _city("London"), address(0), PRICE);
        vm.stopPrank();
        assertEq(usdc.balanceOf(agent), 10 * USDC);
    }

    function _job(uint256 jobId)
        internal
        view
        returns (address, bytes32, address, uint256, uint256, uint256, IERC8183Job.State, uint256)
    {
        IERC8183Job.Job memory j = JobFacet(diamond).getJob(jobId);
        return (j.agent, j.intentId, j.callback, j.budget, j.minerPayment, j.protocolFee, j.state, j.createdAt);
    }
}
