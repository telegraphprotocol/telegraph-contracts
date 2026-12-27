// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";
import "../evm/test/JobConsumers.sol";
import "../evm/facets/MinerRegistryFacet.sol";
import "../evm/facets/PricingFacet.sol";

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
    uint256 internal constant REG_C = 13;

    WeatherReceiver internal callback;

    function setUp() public override {
        super.setUp();
        MinerSeedFacet(diamond).seedMiner(REG_C, minerC, minerC);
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

    function _miners(uint256 n) internal pure returns (uint256[] memory m) {
        uint256[3] memory all = [REG_A, REG_B, REG_C];
        m = new uint256[](n);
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
                assertEq(address(uint160(uint256(logs[i].topics[2]))), queued == 0 ? registrantA : registrantB);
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
                assertEq(first, registrantA, "minerIds[0]'s wallet is the job's miner");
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
        JobFacet(diamond).resolveJob(jobId, keccak256("out"), new uint256[](0), hex"", 0, _answer());
        uint256[] memory m = _miners(2);
        m[1] = 0;
        vm.expectRevert(bytes("zero miner"));
        JobFacet(diamond).resolveJob(jobId, keccak256("out"), m, hex"", 0, _answer());
        m[1] = 999_999;
        vm.expectRevert(bytes("unknown miner"));
        JobFacet(diamond).resolveJob(jobId, keccak256("out"), m, hex"", 0, _answer());
        vm.stopPrank();
    }

    /// One registration id is paid at most once per job.
    function test_refusesADuplicateMiner() public {
        uint256 jobId = _capped(3 * PRICE);
        uint256[] memory m = _miners(2);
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
        _resolve(jobId, 3); // three distinct registration ids pass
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
        0x8f9260c5d2ae4c5546f4212691e64af21f00755fad7cd4b73072273da6cc94cf;

    // ── Per-miner prices (Ahmad, 18 Dec #13) ─────────────────────────────────

    uint256 internal constant PRICE_X = 400_000; // 0.40 USDC, above the floor
    uint256 internal constant PRICE_Y = 900_000; // 0.90 USDC
    address internal registrantX = address(0x7E57);
    address internal registrantY = address(0x7E58);
    uint256 internal regX;
    uint256 internal regY;

    /// X and Y registered through the real facet, each at its own price.
    function _registerPriced() internal {
        _cutMinerRegistry();
        string[] memory one = new string[](1);
        one[0] = "WEATHER_CHECK";
        vm.prank(registrantX);
        regX = MinerRegistryFacet(diamond).registerMiner("ipfs://x", keccak256("x"), payoutA, PRICE_X, one);
        vm.prank(registrantY);
        regY = MinerRegistryFacet(diamond).registerMiner("ipfs://y", keccak256("y"), payoutB, PRICE_Y, one);
    }

    function _priced(uint256 jobId, uint256 a, uint256 b) internal {
        uint256[] memory m = new uint256[](2);
        (m[0], m[1]) = (a, b);
        vm.prank(keeper);
        JobFacet(diamond).resolveJob(jobId, keccak256("out"), m, hex"", 0, _answer());
    }

    function _pricedAsKeeper(uint256 jobId, uint256 a, uint256 b) internal {
        uint256[] memory m = new uint256[](2);
        (m[0], m[1]) = (a, b);
        JobFacet(diamond).resolveJob(jobId, keccak256("out"), m, hex"", 0, _answer());
    }

    /// A priced miner is charged its own price, not the job's quote.
    function test_twoPricedMinersSettleAtTheirOwnPrices() public {
        _registerPriced();
        uint256 jobId = _capped(2 * PRICE);
        vm.recordLogs();
        _priced(jobId, regX, regY);

        assertEq(_pending(), PRICE_X + PRICE_Y, "each payable call at its authorised price");
        assertEq(_ledger(), 2 * PRICE - PRICE_X - PRICE_Y, "the unused budget released");
        assertEq(JobFacet(diamond).totalJobBudget(), 0);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 queued;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics[0] == keccak256("JobSettlementQueued(uint256,address,uint256)")) {
                address payee = address(uint160(uint256(logs[i].topics[2])));
                assertEq(abi.decode(logs[i].data, (uint256)), payee == registrantX ? PRICE_X : PRICE_Y);
                queued++;
            }
        }
        assertEq(queued, 2);
        assertEq(callback.calls(), 1);
    }

    function _raise(uint256 id, address who, bytes32 hash, uint256 price) internal {
        string[] memory one = new string[](1);
        one[0] = "WEATHER_CHECK";
        vm.prank(who);
        MinerRegistryFacet(diamond).updateMiner(id, "ipfs://raised", hash, payoutA, price, one);
    }

    /// GHSA-83qh: a miner that raises its price while a job is open is charged
    /// the old price on it, and the raised one on jobs created after.
    function test_aRaiseNeverReachesAnOpenJob() public {
        _registerPriced();
        uint256 open = _capped(2 * PRICE);
        vm.warp(vm.getBlockTimestamp() + 10);
        _raise(regX, registrantX, keccak256("x-up"), PRICE);
        _priced(open, regX, regY);
        assertEq(_pending(), PRICE_X + PRICE_Y, "the open job keeps X's old price");

        vm.warp(vm.getBlockTimestamp() + 10);
        uint256 later = _capped(2 * PRICE);
        uint256 before = _pending();
        _priced(later, regX, regY);
        assertEq(_pending() - before, PRICE + PRICE_Y, "a job created after the raise pays the new price");
    }

    /// GHSA-83qh: a second raise (or raise, lower, raise) inside the window cannot lift the old price.
    function test_aSecondRaiseKeepsTheOldPrice() public {
        _registerPriced();
        uint256 open = _capped(2 * PRICE);
        _raise(regX, registrantX, keccak256("x-up1"), 999_999);
        vm.roll(block.number + 1);
        _raise(regX, registrantX, keccak256("x-down"), 500_000);
        vm.roll(block.number + 1);
        _raise(regX, registrantX, keccak256("x-up2"), PRICE);
        _priced(open, regX, regY);
        assertEq(_pending(), PRICE_X + PRICE_Y, "the open job keeps X's price from before every raise");
    }

    /// GHSA-83qh: a raise on one payee no longer pushes a fitted job over its budget.
    function test_aRaiseCannotRevertAFittedJob() public {
        _registerPriced();
        uint256 exact = _capped(PRICE_X + PRICE_Y);
        _raise(regX, registrantX, keccak256("x-up"), PRICE);
        _priced(exact, regX, regY);
        assertEq(_pending(), PRICE_X + PRICE_Y);
    }

    /// Two registrations owned by the SAME wallet at different prices ($0.05 and
    /// $0.95) never overwrite each other: each resolves at its own minPriceUsdc.
    function test_sameWalletTwoRegistrationsKeepTheirOwnPrices() public {
        _cutMinerRegistry();
        MinerSeedFacet(diamond).seedIntent("WEATHER_FORECAST");
        string[] memory c = new string[](1);
        c[0] = "WEATHER_CHECK";
        string[] memory f = new string[](1);
        f[0] = "WEATHER_FORECAST";
        vm.startPrank(registrantX);
        uint256 cheapId = MinerRegistryFacet(diamond).registerMiner("ipfs://cheap", keccak256("cheap"), payoutA, 50_000, c);
        uint256 priceyId = MinerRegistryFacet(diamond).registerMiner("ipfs://pricey", keccak256("pricey"), payoutA, 950_000, f);
        vm.stopPrank();

        uint256 jobId = _capped(2 * PRICE);
        vm.recordLogs();
        _priced(jobId, cheapId, priceyId);

        assertEq(_pending(), 50_000 + 950_000, "each registration charged its exact own price");
        assertEq(_ledger(), 2 * PRICE - 1_000_000, "unused budget released");
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256[] memory amounts = new uint256[](2);
        uint256 queued;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics[0] == keccak256("JobSettlementQueued(uint256,address,uint256)")) {
                assertEq(address(uint160(uint256(logs[i].topics[2]))), registrantX);
                amounts[queued++] = abi.decode(logs[i].data, (uint256));
            }
        }
        assertEq(queued, 2);
        assertEq(amounts[0], 50_000, "first registration settled at $0.05");
        assertEq(amounts[1], 950_000, "second registration settled at $0.95");
    }

    /// The job's budget caps the priced charges: over it the resolution is
    /// refused; short of it the rest is released; exactly at it nothing is.
    function test_budgetCapsPricedCharges() public {
        _registerPriced();
        uint256 short = _capped(1_200_000); // X + Y is 1.3
        vm.prank(keeper);
        vm.expectRevert(bytes("over the job's budget"));
        _pricedAsKeeper(short, regX, regY);
        assertEq(_pending(), 0);
        uint256[] memory one = new uint256[](1);
        one[0] = regX;
        vm.prank(keeper);
        JobFacet(diamond).resolveJob(short, keccak256("out"), one, hex"", 0, _answer());
        assertEq(_ledger(), 1_200_000 - PRICE_X, "the part no priced call covers is released");

        _fundWallet(2 * PRICE);
        uint256 exact = _capped(PRICE_X + PRICE_Y);
        _priced(exact, regX, regY);
        assertEq(_ledger(), 1_200_000 - PRICE_X, "nothing left on the exact job");
    }

    /// Out of bounds: registration refuses a price below the floor or above the
    /// 1 USDC cap (Ahmad, 18 Dec #4).
    function test_priceOutOfBoundsIsRefused() public {
        _cutMinerRegistry();
        string[] memory one = new string[](1);
        one[0] = "WEATHER_CHECK";
        vm.startPrank(registrantX);
        vm.expectRevert("MinerRegistryFacet: below min floor");
        MinerRegistryFacet(diamond).registerMiner("ipfs://x", keccak256("x"), payoutA, 9_999, one);
        vm.expectRevert("MinerRegistryFacet: price too high");
        MinerRegistryFacet(diamond).registerMiner("ipfs://x", keccak256("x2"), payoutA, 1_000_001, one);
        vm.stopPrank();
    }

    /// Even if a miner's recorded price exceeds the job's quote, settle caps
    /// the charge at the quote the agent committed to at createJob.
    function test_settleCapsChargeAtQuote() public {
        _cutMinerRegistry();
        string[] memory one = new string[](1);
        one[0] = "WEATHER_CHECK";
        vm.prank(registrantY);
        uint256 idY = MinerRegistryFacet(diamond).registerMiner("ipfs://y", keccak256("y"), payoutB, PRICE_Y, one);
        // Lower jobBasePrice after registration so quote (0.50) < miner price (0.90).
        JobFacet(diamond).setJobBasePrice(500_000);
        uint256 jobId = _capped(500_000);
        uint256[] memory m = new uint256[](1);
        m[0] = idY;
        vm.prank(keeper);
        JobFacet(diamond).resolveJob(jobId, keccak256("out"), m, hex"", 0, _answer());
        assertEq(_pending(), 500_000, "capped at quote");
        assertEq(_ledger(), 0);
    }

    /// A miner registered before per-miner pricing has no price on record and
    /// settles at the job's quote, as it always did.
    function test_unpricedMinerSettlesAtTheQuote() public {
        _registerPriced();
        uint256 jobId = _capped(2 * PRICE);
        _priced(jobId, regX, REG_A);
        assertEq(_pending(), PRICE_X + PRICE, "the priced one at its price, the seeded one at the quote");
        assertEq(_ledger(), 2 * PRICE - PRICE_X - PRICE);
    }

    /// The multiplier of the job's intent scales a priced miner's charge, the
    /// same floor x multiplier every rail books.
    function test_pricedMinerChargesWithTheDemandMultiplier() public {
        _registerPriced();
        PricingFacet(diamond).setDemandTiers([uint256(100), 200, 300, 400], [uint256(20_000), 20_000, 20_000, 20_000]);
        PricingFacet(diamond).setVolumeOracle(address(this));
        bytes32[] memory ids = new bytes32[](1);
        ids[0] = WEATHER;
        uint256[] memory vols = new uint256[](1);
        vols[0] = 500;
        PricingFacet(diamond).setIntentVolumes(ids, vols);

        uint256 jobId = _capped(3 * PRICE); // the quote is 2x too: 2 <= 3
        uint256[] memory m = new uint256[](1);
        m[0] = regX;
        vm.prank(keeper);
        JobFacet(diamond).resolveJob(jobId, keccak256("out"), m, hex"", 0, _answer());
        assertEq(_pending(), 2 * PRICE_X, "0.40 at 2x");
        assertEq(_ledger(), 3 * PRICE - 2 * PRICE_X);
    }
}
