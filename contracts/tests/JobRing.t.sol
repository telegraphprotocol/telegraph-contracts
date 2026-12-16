// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";
import "../evm/libraries/LibJobRing.sol";

/// Job records live in a ring of reused slots (LibJobRing): a new storage slot
/// costs ~9x an update on Sepolia's pricing.
contract JobRingTest is FlywheelFixture {
    bytes32 internal constant WEATHER = keccak256("WEATHER_CHECK");
    address internal asker = address(0xA9E47);
    uint256 internal constant SIZE = LibJobRing.SIZE;

    function setUp() public override {
        super.setUp();
        JobFacet(diamond).setJobBasePrice(1 * USDC);
        usdc.mint(asker, 10_000 * USDC);
        vm.prank(asker);
        usdc.approve(diamond, 10_000 * USDC); // jobs are paid from the wallet
    }

    function _city() internal pure returns (OnChainData memory p) {
        p.strings = new string[](1);
        p.strings[0] = "London";
    }

    function _create() internal returns (uint256 id) {
        vm.prank(asker);
        id = JobFacet(diamond).createJob(WEATHER, _city(), address(0));
    }

    function _resolve(uint256 id) internal {
        vm.prank(keeper);
        JobFacet(diamond).transitionToTerminal(id, keccak256("answer"), payoutA, hex"", 0, _city());
    }

    function _state(uint256 id) internal view returns (IERC8183Job.State) {
        return IERC8183Job(diamond).getJob(id).state;
    }

    /// The job SIZE later takes a finished job's slot: the old one's state
    /// stays readable, its record and output move to its events, and it can no
    /// longer be resolved, failed or cancelled. Steady state costs less than
    /// the first lap (no new storage).
    function test_aSlotIsReusedAndTheOldJobStaysReadable() public {
        uint256 first = _create();
        _resolve(first);
        assertEq(IERC8183Job(diamond).getJobOutput(first), keccak256("answer"));
        uint256 g0 = gasleft();
        _create(); // job 1, a cold slot
        uint256 coldGas = g0 - gasleft();
        for (uint256 i = 2; i < SIZE; i++) _create();

        g0 = gasleft();
        uint256 reused = _create(); // job SIZE: job 0's slot
        uint256 warmGas = g0 - gasleft();
        assertEq(reused, first + SIZE);
        emit log_named_uint("createJob, cold slot", coldGas);
        emit log_named_uint("createJob, reused slot", warmGas);
        assertLt(warmGas * 10, coldGas * 7, "a reused slot costs well under a cold one");

        assertEq(uint256(_state(first)), uint256(IERC8183Job.State.Terminal), "the old job's state survives");
        assertEq(IERC8183Job(diamond).getJob(first).agent, address(0), "its record is the new job's now");
        assertEq(IERC8183Job(diamond).getJob(reused).agent, asker);
        assertEq(uint256(_state(reused)), uint256(IERC8183Job.State.Funded));
        assertEq(IERC8183Job(diamond).getJobOutput(first), bytes32(0), "the output lives in JobOutput now");
        assertEq(IERC8183Job(diamond).getJobOutput(reused), bytes32(0), "not the previous job's answer");

        vm.prank(asker);
        vm.expectRevert(bytes("no such job"));
        JobFacet(diamond).cancelJob(first);

        vm.prank(keeper);
        vm.expectRevert(bytes("no such job"));
        JobFacet(diamond).transitionToTerminal(first, keccak256("x"), payoutA, hex"", 0, _city());
    }

    /// A slot still holding a funded job waits out that job's cancel lock;
    /// past it, the next createJob refunds it as its agent's cancel would and
    /// takes the slot, so one job left unresolved cannot stop jobs for everyone.
    function test_aStuckJobIsRefundedOnceItsCancelLockHasPassed() public {
        uint256 first = _create();
        for (uint256 i = 1; i < SIZE; i++) _create();
        vm.prank(asker);
        vm.expectRevert(bytes("job ring full"));
        JobFacet(diamond).createJob(WEATHER, _city(), address(0));

        (uint256 depositedBefore,,,) = LedgerFacet(diamond).ledgerAccount(asker);
        uint256 walletBefore = usdc.balanceOf(asker);
        uint256 owedBefore = TreasuryFacet(diamond).protocolFeesOwed();
        vm.warp(block.timestamp + 1 hours);
        assertEq(_create(), first + SIZE);
        assertEq(uint256(_state(first)), uint256(IERC8183Job.State.Cancelled), "the stuck job was refunded");
        assertEq(TreasuryFacet(diamond).protocolFeesOwed(), owedBefore, "no fee");
        (uint256 depositedAfter,,,) = LedgerFacet(diamond).ledgerAccount(asker);
        assertEq(depositedAfter, depositedBefore + 1 * USDC, "its whole price back to the ledger");
        assertEq(usdc.balanceOf(asker), walletBefore - 1 * USDC, "the new job paid from the wallet");
    }

    /// The price and fee are in JobCreated: the record on chain is reused.
    function test_jobCreatedCarriesThePriceAndFee() public {
        vm.recordLogs();
        _create();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 topic = keccak256("JobCreated(uint256,address,bytes32,address,uint256,(address[],uint256[],string[],bool[]),uint256,uint256)");
        bool seen;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics[0] != topic) continue;
            (,,,, uint256 budget, uint256 fee) = abi.decode(logs[i].data, (bytes32, address, uint256, OnChainData, uint256, uint256));
            assertEq(budget, 1 * USDC);
            assertEq(fee, 0);
            seen = true;
        }
        assertTrue(seen);
    }

    function test_jobsByAgentPointsToTheEvents() public {
        vm.expectRevert(bytes("jobsByAgent: read JobCreated events (agent is indexed)"));
        IERC8183Job(diamond).jobsByAgent(asker);
    }

    /// A job's status takes 4 bits in a shared word (AUDIT #2): JobState + 1
    /// must fit them, or a new state would spill into the next job's bits.
    function test_jobStateFitsItsStatusBits() public pure {
        assertLe(uint256(type(DiamondStorage.JobState).max) + 1, LibJobRing.MAX_STATES);
        assertEq(LibJobRing.MAX_STATES, 15, "4 bits: 0 means never created");
    }

    /// Neighbours in one status word, and across two words, keep their own state.
    function test_statusBitsOfNeighboursStayApart() public {
        uint8[5] memory ids = [62, 63, 64, 65, 127];
        DiamondStorage.JobState[5] memory st = [
            DiamondStorage.JobState.Cancelled,
            DiamondStorage.JobState.Terminal,
            DiamondStorage.JobState.Cancelled,
            DiamondStorage.JobState.Funded,
            DiamondStorage.JobState.Cancelled
        ];
        for (uint256 i = 0; i < ids.length; i++) LibJobRing.setState(ids[i], LibJobRing.at(ids[i]), st[i]);
        LibJobRing.setState(63, LibJobRing.at(63), DiamondStorage.JobState.Cancelled); // rewrite keeps neighbours
        st[1] = DiamondStorage.JobState.Cancelled;
        for (uint256 i = 0; i < ids.length; i++) assertEq(LibJobRing.statusOf(ids[i]), uint256(st[i]) + 1);
        assertEq(LibJobRing.statusOf(61), 0);
        assertEq(LibJobRing.statusOf(66), 0);
        assertEq(LibJobRing.statusOf(128), 0);
    }
}
