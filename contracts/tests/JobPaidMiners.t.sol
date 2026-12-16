// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";
import "../evm/test/JobConsumers.sol";

/// A job pays every miner whose answer the delivered one uses (Ahmed,
/// 2026-11-13): one call at the job's price each, from what the agent reserved
/// (maxBudget, from its wallet), never above it; the rest goes to its ledger.
/// A failure refunds in full into the ledger unless the request is invalid
/// (reason 2: less 2% of one call). Cancel refunds in full (Umar, 2026-11-05).
contract JobPaidMinersTest is FlywheelFixture {
    using stdStorage for StdStorage;

    bytes32 internal constant WEATHER = keccak256("WEATHER_CHECK");
    uint256 internal constant PRICE = 1 * USDC;
    uint256 internal constant JOB_FEE = PRICE * 200 / 10_000;
    address internal minerC = address(0xC0C);

    WeatherReceiver internal callback;

    function setUp() public override {
        super.setUp();
        JobFacet(diamond).setJobBasePrice(PRICE);
        callback = new WeatherReceiver(diamond);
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

    function _miners(uint256 n) internal view returns (address[] memory m) {
        address[3] memory all = [payoutA, payoutB, minerC];
        m = new address[](n);
        for (uint256 i = 0; i < n; i++) {
            m[i] = all[i];
        }
    }

    function _capped(uint256 maxBudget) internal returns (uint256 jobId) {
        vm.prank(agent);
        jobId = JobFacet(diamond).createJobCapped(WEATHER, _city(), address(callback), maxBudget);
    }

    function _resolve(uint256 jobId, uint256 n) internal {
        vm.prank(keeper);
        JobFacet(diamond).resolveJob(jobId, keccak256("out"), _miners(n), hex"", 0, _answer());
    }

    function _wallet() internal view returns (uint256) {
        return usdc.balanceOf(agent);
    }

    function _ledger() internal view returns (uint256) {
        return _deposited(agent);
    }

    function _owedFees() internal view returns (uint256) {
        return TreasuryFacet(diamond).protocolFeesOwed();
    }

    function _pending() internal view returns (uint256) {
        return RevenueFacet(diamond).pendingJobUSDC();
    }

    // ── What a job takes ────────────────────────────────────────────────────

    function test_takesMaxBudget_createJobTakesThePrice() public {
        uint256 capped = _capped(3 * PRICE);
        assertEq(_wallet(), 7 * USDC, "maxBudget is taken from the wallet");
        IERC8183Job.Job memory j = JobFacet(diamond).getJob(capped);
        assertEq(j.budget, 3 * PRICE);
        assertEq(j.minerPayment, PRICE, "one call's price: budget / price = 3 calls");
        assertEq(j.protocolFee, 0);

        vm.prank(agent);
        uint256 plain = JobFacet(diamond).createJob(WEATHER, _city(), address(callback));
        assertEq(JobFacet(diamond).getJob(plain).budget, PRICE, "no maxBudget: the price alone");
        assertEq(JobFacet(diamond).getJob(plain).minerPayment, PRICE);
        assertEq(JobFacet(diamond).totalJobBudget(), 4 * PRICE);
        assertEq(_wallet(), 6 * USDC);
        assertEq(_ledger(), 0, "nothing goes to the ledger before the job ends");
    }

    /// Paid in the call, maxBudget is a price cap: the job takes the price
    /// alone and pays one miner. A direct call without payNow reserves.
    function test_payInTheCallTakesThePrice() public {
        vm.prank(agent);
        uint256 jobId = JobFacet(diamond).createJobAndPay(WEATHER, _city(), address(0), 2 * PRICE);
        assertEq(_wallet(), 9 * USDC, "the price only");
        assertEq(JobFacet(diamond).getJob(jobId).budget, PRICE);
        vm.prank(keeper);
        vm.expectRevert(bytes("over the job's budget"));
        JobFacet(diamond).resolveJob(jobId, keccak256("out"), _miners(2), hex"", 0, _answer());
        _resolve(jobId, 1);
        assertEq(_ledger(), 0, "nothing to release");

        vm.startPrank(agent);
        uint256 direct = JobFacet(diamond).createJobForMiner(WEATHER, REG_A, _city(), address(0), 2 * PRICE, false);
        uint256 paid = JobFacet(diamond).createJobForMiner(WEATHER, REG_A, _city(), address(0), 2 * PRICE, true);
        vm.stopPrank();
        assertEq(JobFacet(diamond).getJob(direct).budget, 2 * PRICE, "without payNow: maxBudget");
        assertEq(JobFacet(diamond).getJob(paid).budget, PRICE, "with payNow: the price");
        assertEq(_wallet(), 6 * USDC);
    }

    /// The JobCreated event carries what the job took.
    function test_jobCreatedCarriesTheReserve() public {
        vm.recordLogs();
        _capped(3 * PRICE);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 created =
            keccak256("JobCreated(uint256,address,bytes32,address,uint256,(address[],uint256[],string[],bool[]),uint256,uint256)");
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics[0] == created) {
                (,,,, uint256 budget, uint256 fee) =
                    abi.decode(logs[i].data, (bytes32, address, uint256, OnChainData, uint256, uint256));
                assertEq(budget, 3 * PRICE);
                assertEq(fee, 0);
                return;
            }
        }
        fail("no JobCreated");
    }

    /// A refund is a ledger deposit, which holds at most a uint64.
    function test_refusesABudgetTheLedgerCannotRefund() public {
        uint256 big = uint256(type(uint64).max) + 1;
        usdc.mint(agent, big);
        vm.prank(agent);
        usdc.approve(diamond, big);
        vm.prank(agent);
        vm.expectRevert(bytes("job budget too large"));
        JobFacet(diamond).createJobCapped(WEATHER, _city(), address(0), big);
    }

    // ── Several miners, within maxBudget ────────────────────────────────────

    function test_paysEachMinerOneCallAndReleasesTheRest() public {
        uint256 jobId = _capped(3 * PRICE);
        vm.recordLogs();
        _resolve(jobId, 2);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertEq(_pending(), 2 * PRICE, "two miners, one call each, into the next split");
        assertEq(_owedFees(), 0, "no fee on a job: the split takes its share");
        assertEq(_ledger(), PRICE, "the third call goes to the agent's ledger");
        assertEq(_wallet(), 7 * USDC);
        assertEq(JobFacet(diamond).totalJobBudget(), 0);
        assertEq(callback.calls(), 1, "one answer, once");
        assertEq(callback.lastValue(), 12);

        uint256 queued;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics[0] == keccak256("JobSettlementQueued(uint256,address,uint256)")) {
                assertEq(address(uint160(uint256(logs[i].topics[2]))), queued == 0 ? payoutA : payoutB);
                assertEq(abi.decode(logs[i].data, (uint256)), PRICE);
                queued++;
            }
            if (logs[i].topics[0] == keccak256("JobTerminal(uint256,uint256,uint256)")) {
                (uint256 fee, uint256 paid) = abi.decode(logs[i].data, (uint256, uint256));
                assertEq(fee, 0);
                assertEq(paid, 2 * PRICE);
            }
            if (logs[i].topics[0] == keccak256("JobOutput(uint256,bytes32,address)")) {
                (, address first) = abi.decode(logs[i].data, (bytes32, address));
                assertEq(first, payoutA, "miners[0] is the job's miner");
            }
        }
        assertEq(queued, 2, "one queued payment per miner");
    }

    /// The boundary: n calls fit exactly; one unit short refuses the n-th.
    function test_neverAboveMaxBudget() public {
        uint256 exact = _capped(3 * PRICE);
        _resolve(exact, 3);
        assertEq(_pending(), 3 * PRICE, "three calls fit 3x the price exactly");
        assertEq(_ledger(), 0, "nothing left to release");

        _fundWallet(10 * USDC);
        uint256 short = _capped(3 * PRICE - 1);
        vm.prank(keeper);
        vm.expectRevert(bytes("over the job's budget"));
        JobFacet(diamond).resolveJob(short, keccak256("out"), _miners(3), hex"", 0, _answer());
        _resolve(short, 2);
        assertEq(_ledger(), PRICE - 1, "the part short of a call is released");
    }

    function test_createJobPaysOneMinerOnly() public {
        vm.prank(agent);
        uint256 jobId = JobFacet(diamond).createJob(WEATHER, _city(), address(callback));
        vm.prank(keeper);
        vm.expectRevert(bytes("over the job's budget"));
        JobFacet(diamond).resolveJob(jobId, keccak256("out"), _miners(2), hex"", 0, _answer());

        vm.prank(keeper);
        JobFacet(diamond).transitionToTerminal(jobId, keccak256("out"), payoutA, hex"", 0, _answer());
        assertEq(_pending(), PRICE);
        assertEq(_owedFees(), 0);
        assertEq(_ledger(), 0);
        assertEq(callback.calls(), 1);
    }

    /// The single-miner call releases the unused reserve too.
    function test_transitionToTerminalReleasesTheRest() public {
        uint256 jobId = _capped(2 * PRICE);
        vm.prank(keeper);
        JobFacet(diamond).transitionToTerminal(jobId, keccak256("out"), payoutA, hex"", 0, _answer());
        assertEq(_pending(), PRICE);
        assertEq(_ledger(), PRICE);
        assertEq(JobFacet(diamond).totalJobBudget(), 0);
    }

    /// A ring slot reused by a one-call job does not keep the earlier job's price.
    function test_aReusedSlotTakesItsOwnPrice() public {
        _fundWallet(4102 * PRICE);
        JobFacet(diamond).setJobBasePrice(2 * PRICE);
        uint256 first = _capped(6 * PRICE);
        _resolve(first, 1);
        JobFacet(diamond).setJobBasePrice(PRICE);
        for (uint256 i = 1; i < LibJobRing.SIZE; i++) {
            vm.prank(agent);
            JobFacet(diamond).createJob(WEATHER, _city(), address(0));
        }
        vm.prank(agent);
        uint256 reused = JobFacet(diamond).createJob(WEATHER, _city(), address(0));
        assertEq(reused % LibJobRing.SIZE, first % LibJobRing.SIZE);
        assertEq(JobFacet(diamond).getJob(reused).minerPayment, PRICE, "its own price, not the slot's last");
        vm.prank(keeper);
        vm.expectRevert(bytes("over the job's budget"));
        JobFacet(diamond).resolveJob(reused, keccak256("out"), _miners(2), hex"", 0, _answer());
        _resolve(reused, 1);
        assertEq(_ledger(), 4 * PRICE, "the first job's unused 2 calls; the reused one released nothing");
    }

    function test_refusesNoMinerOrAZeroMiner() public {
        uint256 jobId = _capped(3 * PRICE);
        vm.startPrank(keeper);
        vm.expectRevert(bytes("zero miner"));
        JobFacet(diamond).resolveJob(jobId, keccak256("out"), new address[](0), hex"", 0, _answer());
        address[] memory m = _miners(2);
        m[1] = address(0);
        vm.expectRevert(bytes("zero miner"));
        JobFacet(diamond).resolveJob(jobId, keccak256("out"), m, hex"", 0, _answer());
        vm.stopPrank();
    }

    /// One address is paid at most once per job.
    function test_refusesADuplicateMiner() public {
        uint256 jobId = _capped(3 * PRICE);
        address[] memory m = _miners(2);
        m[1] = m[0];
        vm.prank(keeper);
        vm.expectRevert(bytes("duplicate miner"));
        JobFacet(diamond).resolveJob(jobId, keccak256("out"), m, hex"", 0, _answer());
        m = _miners(3);
        m[2] = m[0];
        vm.prank(keeper);
        vm.expectRevert(bytes("duplicate miner"));
        JobFacet(diamond).resolveJob(jobId, keccak256("out"), m, hex"", 0, _answer());
        m = _miners(3);
        m[2] = m[1];
        vm.prank(keeper);
        vm.expectRevert(bytes("duplicate miner"));
        JobFacet(diamond).resolveJob(jobId, keccak256("out"), m, hex"", 0, _answer());
        _resolve(jobId, 3); // three distinct miners pass
    }

    function test_onlyTheSettlementSender() public {
        uint256 jobId = _capped(3 * PRICE);
        vm.prank(agent);
        vm.expectRevert("not authorized to resolve job");
        JobFacet(diamond).resolveJob(jobId, keccak256("out"), _miners(1), hex"", 0, _answer());
    }

    /// The quorum signs resolveJobMessage: with the bypass off, an empty
    /// signature resolves nothing.
    function test_resolveJobNeedsTheQuorum() public {
        uint256 jobId = _capped(2 * PRICE);
        ValidatorRegistryFacet(diamond).setBLSBypass(true, false);
        vm.prank(keeper);
        vm.expectRevert();
        JobFacet(diamond).resolveJob(jobId, keccak256("out"), _miners(2), hex"", 0, _answer());
        assertEq(_pending(), 0);
    }

    // ── Exactly once ────────────────────────────────────────────────────────

    function test_settlesExactlyOnce() public {
        uint256 jobId = _capped(3 * PRICE);
        _resolve(jobId, 2);
        uint256 pending = _pending();
        uint256 ledger = _ledger();

        vm.startPrank(keeper);
        vm.expectRevert(bytes("job not fundable"));
        JobFacet(diamond).resolveJob(jobId, keccak256("out"), _miners(2), hex"", 0, _answer());
        vm.expectRevert(bytes("job not fundable"));
        JobFacet(diamond).transitionToTerminal(jobId, keccak256("out"), payoutA, hex"", 0, _answer());
        vm.expectRevert(bytes("job not fundable"));
        JobFacet(diamond).failJob(jobId, 1, hex"", 0);
        vm.stopPrank();
        vm.expectRevert(bytes("job not fundable"));
        JobFacet(diamond).jobFailFee(jobId, 2);
        vm.warp(block.timestamp + 1 hours);
        vm.prank(agent);
        vm.expectRevert(bytes("not fundable"));
        JobFacet(diamond).cancelJob(jobId);

        assertEq(_pending(), pending, "no second payment");
        assertEq(_ledger(), ledger, "no second release");
        assertEq(callback.calls(), 1);
    }

    function test_failedThenResolvedIsRefused() public {
        uint256 jobId = _capped(2 * PRICE);
        vm.prank(keeper);
        JobFacet(diamond).failJob(jobId, 1, hex"", 0);
        uint256 ledger = _ledger();
        vm.startPrank(keeper);
        vm.expectRevert(bytes("job not fundable"));
        JobFacet(diamond).resolveJob(jobId, keccak256("out"), _miners(1), hex"", 0, _answer());
        vm.expectRevert(bytes("job not fundable"));
        JobFacet(diamond).failJob(jobId, 2, hex"", 0);
        vm.stopPrank();
        assertEq(_pending(), 0, "a failed job pays no miner");
        assertEq(_ledger(), ledger, "refunded once");
        assertEq(_owedFees(), 0);
    }

    // ── Refunds ─────────────────────────────────────────────────────────────

    /// No usable answer (no miner, or the node's own failure): everything back.
    function test_failureRefundsInFull() public {
        uint256 a = _capped(3 * PRICE);
        uint256 b = _capped(PRICE);
        assertEq(JobFacet(diamond).jobFailFee(a, 1), 0, "what the node logs");
        assertEq(JobFacet(diamond).jobFailFee(b, 3), 0);
        vm.startPrank(keeper);
        JobFacet(diamond).failJob(a, 1, hex"", 0);
        JobFacet(diamond).failJob(b, 3, hex"", 0);
        vm.stopPrank();
        assertEq(_ledger(), 4 * PRICE, "refunded in full, into the ledger");
        assertEq(_owedFees(), 0, "no fee");
        assertEq(JobFacet(diamond).totalJobBudget(), 0);
    }

    /// An invalid request keeps the 2% of the price, never of the reserve.
    function test_invalidRequestKeepsTheFee() public {
        uint256 jobId = _capped(3 * PRICE);
        vm.prank(agent);
        uint256 plain = JobFacet(diamond).createJob(WEATHER, _city(), address(0));
        assertEq(JobFacet(diamond).jobFailFee(jobId, 2), JOB_FEE, "what the node logs: 2% of one call");
        vm.startPrank(keeper);
        JobFacet(diamond).failJob(jobId, 2, hex"", 0);
        JobFacet(diamond).failJob(plain, 2, hex"", 0);
        vm.stopPrank();
        assertEq(_ledger(), 4 * PRICE - 2 * JOB_FEE);
        assertEq(_owedFees(), 2 * JOB_FEE, "owed to the Treasury");
        assertEq(JobFacet(diamond).totalJobBudget(), 0);
        _claimFees();
        assertEq(usdc.balanceOf(treasury), 2 * JOB_FEE);
    }

    /// Before a Treasury is set nothing is kept, as with TreasuryFacet's own fees.
    function test_noTreasuryKeepsNothing() public {
        uint256 jobId = _capped(3 * PRICE);
        stdstore.target(diamond).sig(TreasuryFacet.getTreasury.selector).checked_write(address(0));
        assertEq(JobFacet(diamond).jobFailFee(jobId, 2), 0);
        vm.prank(keeper);
        JobFacet(diamond).failJob(jobId, 2, hex"", 0);
        assertEq(_ledger(), 3 * PRICE);
        assertEq(_owedFees(), 0);
    }

    /// Cancel keeps nothing on the ledger stack.
    function test_cancelRefundsInFull() public {
        uint256 jobId = _capped(3 * PRICE);
        vm.warp(block.timestamp + 1 hours);
        vm.prank(agent);
        JobFacet(diamond).cancelJob(jobId);
        assertEq(_ledger(), 3 * PRICE);
        assertEq(_owedFees(), 0);
    }

    /// Pinned against pkg/crypto/bls TestJobPaidMessageHashVector.
    function test_resolveJobMessageMatchesGo() public view {
        assertEq(block.chainid, 31337);
        assertEq(ValidatorRegistryFacet(diamond).validatorSetId(), bytes32(0));
        bytes32 got = JobFacet(diamond).resolveJobMessage(7, keccak256("out"), _miners(2), _answer());
        assertEq(got, RESOLVE_JOB_MESSAGE_VECTOR, "resolveJobMessage drifted from Go");
    }

    bytes32 internal constant RESOLVE_JOB_MESSAGE_VECTOR =
        0x25f0bc1488bf40a92e31dab9b71aea27c9221790c11e8a5d88cb6c63ff54f428;
}
