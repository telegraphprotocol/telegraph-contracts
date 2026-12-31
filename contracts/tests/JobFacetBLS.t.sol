// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "../evm/facets/JobFacet.sol";
import "../evm/facets/ValidatorRegistryFacet.sol";
import "../evm/libraries/DiamondStorage.sol";
import "../evm/libraries/LibJobRing.sol";
import "../evm/libraries/LibDiamond.sol";
import "../evm/test/SimpleERC20.sol";
import "../evm/interfaces/OnChainData.sol";

/// transitionToTerminal takes the same quorum as submitEpoch (whitepaper v2
/// §8.7), over a message that binds the callback's response, with real BLS
/// crypto. Keys and aggregate signatures come from
/// pkg/crypto/bls/testvectors/submit_epoch.json, written by
/// `go test ./pkg/crypto/bls -run TestVectors -update`.
contract JobFacetBLSHarness is JobFacet, ValidatorRegistryFacet {
    function __setMachinaToken(address token) external {
        DiamondStorage.getStorage().machinaToken = token;
    }

    function __setOwner(address o) external {
        LibDiamond.setContractOwner(o);
    }

    function __setSettlementOracle(address o) external {
        DiamondStorage.getStorage().settlementOracle = o;
    }

    // Test-only: seed a Funded job directly, bypassing the full
    // createJob/escrow/pricing flow, this test targets the BLS gate
    // specifically, not the financial flow (covered elsewhere).
    function __seedFundedJob(uint256 jobId) external {
        __seedFundedJobWithCallback(jobId, address(0));
    }

    function __seedFundedJobWithCallback(uint256 jobId, address callback) public {
        DiamondStorage.Job storage j = LibJobRing.layout().ring[jobId % LibJobRing.SIZE];
        j.agent = address(this);
        j.createdAt = uint40(block.timestamp);
        j.ringId = uint48(jobId + 1);
        j.callback = callback;
        LibJobRing.setState(jobId, j, DiamondStorage.JobState.Funded);
    }

    function __setCallbackGas(uint32 g) external {
        LibParams.Layout storage l = LibParams.layout();
        if (!l.set) {
            l.params = LibParams.defaults();
            l.set = true;
        }
        l.params.jobCallbackGas = g;
    }

    function __jobState(uint256 jobId) external view returns (DiamondStorage.JobState) {
        return LibJobRing.layout().ring[jobId % LibJobRing.SIZE].state;
    }

    /// Test-only: a seated member's profile gone, as withdraw left it before
    /// it refused a seated manager (audit D-R04). Kept to prove a dead seat
    /// cannot sign and moves no other member's bit.
    function __removeProfile(address manager) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        delete ds.operatorToManager[ds.validatorsByManager[manager].operatorKey];
        delete ds.validatorsByManager[manager];
        uint256 len = ds.validatorList.length;
        for (uint256 i = 0; i < len; i++) {
            if (ds.validatorList[i] == manager) {
                ds.validatorList[i] = ds.validatorList[len - 1];
                ds.validatorList.pop();
                break;
            }
        }
    }
}

/// A job callback that spends every unit of gas it is given.
contract BurnAllGasCallback {
    function subnetMessage(uint256, bool, OnChainData calldata, string calldata) external pure {
        while (true) {}
    }
}

/// A job callback that records the gas it was given.
contract GasMeterCallback {
    uint256 public seen;

    function subnetMessage(uint256, bool, OnChainData calldata, string calldata) external {
        seen = gasleft();
    }
}

/// A job callback that records what it was told.
contract RecordingCallback {
    string public firstString;
    bool public called;
    bool public lastOk;
    string public lastError;

    function subnetMessage(uint256, bool ok, OnChainData calldata response, string calldata err) external {
        called = true;
        lastOk = ok;
        lastError = err;
        if (response.strings.length > 0) firstString = response.strings[0];
    }
}

contract JobFacetBLSTest is Test {
    JobFacetBLSHarness internal harness;
    SimpleERC20 internal machina;
    string internal fx;

    // Must match pkg/crypto/bls/hashes_test.go, which signs these jobs.
    uint256 internal constant JOB_ID = 1;
    bytes32 internal constant OUTPUT_HASH = keccak256("output");
    address internal constant MINER = address(0xB1);
    uint256 internal constant BITS_012 = 7; // validators 0, 1, 2: tau at four

    function setUp() public {
        fx = vm.readFile("../pkg/crypto/bls/testvectors/submit_epoch.json");

        harness = new JobFacetBLSHarness();
        // The fixtures are signed for this exact address (it is part of
        // Validator_Set_ID), so the harness must land where Go expects it.
        assertEq(address(harness), vm.parseJsonAddress(fx, ".diamond"), "harness moved: regenerate the fixtures");

        machina = new SimpleERC20("Stake", "STK", 18);
        harness.__setMachinaToken(address(machina));

        harness.__setOwner(address(this));
        harness.__setSettlementOracle(address(this)); // the owner no longer resolves as itself
        harness.setValidatorRegistrationOpen(true);

        for (uint256 i = 0; i < 4; i++) {
            _registerValidator(i);
        }
        // One epoch boundary, so all four are in the frozen set.
        vm.prank(address(harness));
        harness.recomputeActiveSet();
    }

    function _registerValidator(uint256 i) internal {
        address manager = address(uint160(0xCCC1 + i));
        string memory idx = vm.toString(i);
        machina.mint(manager, 100 ether);
        vm.prank(address(uint160(0xD001 + i)));
        harness.approveOperatorManager(manager);
        vm.startPrank(manager);
        machina.approve(address(harness), 100 ether);
        harness.registerValidatorProfile(
            address(uint160(0xD001 + i)),
            vm.parseJsonBytes(fx, string.concat(".pubkeys[", idx, "]")),
            vm.parseJsonBytes(fx, string.concat(".pop_sigs[", idx, "]")),
            100 ether
        );
        vm.stopPrank();
    }

    function _sig(string memory name) internal view returns (bytes memory) {
        return vm.parseJsonBytes(fx, string.concat(".", name));
    }

    function _empty() internal pure returns (OnChainData memory r) {}

    function _answer() internal pure returns (OnChainData memory r) {
        r.addresses = new address[](1);
        r.addresses[0] = MINER;
        r.integers = new uint256[](1);
        r.integers[0] = 42;
        r.strings = new string[](1);
        r.strings[0] = "sunny";
        r.bools = new bool[](1);
        r.bools[0] = true;
    }

    function _longAnswer() internal pure returns (OnChainData memory r) {
        bytes memory text = new bytes(32_000);
        for (uint256 i = 0; i < text.length; i++) {
            text[i] = "a";
        }
        r.strings = new string[](1);
        r.strings[0] = string(text);
    }

    function test_JobMessageMatchesGo() public view {
        assertEq(
            harness.jobMessage(JOB_ID, OUTPUT_HASH, MINER, _empty()),
            vm.parseJsonBytes32(fx, ".job_message_empty"),
            "job message drifted from Go (empty response)"
        );
        assertEq(
            harness.jobMessage(JOB_ID, OUTPUT_HASH, MINER, _answer()),
            vm.parseJsonBytes32(fx, ".job_message_answer"),
            "job message drifted from Go (answer)"
        );
    }

    function test_QuorumResolvesAndTheCallbackGetsTheSignedAnswer() public {
        RecordingCallback cb = new RecordingCallback();
        harness.__seedFundedJobWithCallback(JOB_ID, address(cb));
        harness.transitionToTerminal(JOB_ID, OUTPUT_HASH, MINER, _sig("job_sig_012_answer"), BITS_012, _answer());
        assertEq(uint256(harness.__jobState(JOB_ID)), uint256(DiamondStorage.JobState.Terminal));
        assertEq(cb.firstString(), "sunny");
    }

    /// The sender cannot hand the callback an answer the quorum did not sign.
    function test_RejectsAChangedCallbackAnswer() public {
        harness.__seedFundedJob(JOB_ID);
        OnChainData memory forged = _answer();
        forged.strings[0] = "stormy";
        vm.expectRevert();
        harness.transitionToTerminal(JOB_ID, OUTPUT_HASH, MINER, _sig("job_sig_012_answer"), BITS_012, forged);
    }

    function test_RejectsAChangedMiner() public {
        harness.__seedFundedJob(JOB_ID);
        vm.expectRevert();
        harness.transitionToTerminal(JOB_ID, OUTPUT_HASH, address(0xBAD), _sig("job_sig_012_empty"), BITS_012, _empty());
    }

    function test_RejectsBelowQuorum() public {
        // Two of four is below tau = 3, whatever the signature.
        harness.__seedFundedJob(JOB_ID);
        vm.expectRevert("below quorum threshold");
        harness.transitionToTerminal(JOB_ID, OUTPUT_HASH, MINER, _sig("job_sig_012_empty"), 3, _empty());
    }

    function test_RejectsSignatureFromAnotherChain() public {
        // Signed on chain 31337. A chain split copies validatorSetId, so the
        // message carries block.chainid itself.
        harness.__seedFundedJob(JOB_ID);
        vm.chainId(1);
        vm.expectRevert();
        harness.transitionToTerminal(JOB_ID, OUTPUT_HASH, MINER, _sig("job_sig_012_empty"), BITS_012, _empty());
    }

    function test_RejectsAWithdrawnMembersBit() public {
        // Validator 2 leaves mid-period: its seat stays, but its bit no longer signs.
        // withdraw refuses while it holds a seat (D-R04): written directly.
        vm.prank(address(0xCCC3));
        harness.initiateUnbond();
        vm.warp(block.timestamp + 21 days);
        vm.prank(address(0xCCC3));
        vm.expectRevert("still in the active set until the next recompute");
        harness.withdraw();
        harness.__removeProfile(address(0xCCC3));
        harness.__seedFundedJob(JOB_ID);
        vm.expectRevert("bitmap selects inactive validator");
        harness.transitionToTerminal(JOB_ID, OUTPUT_HASH, MINER, _sig("job_sig_012_empty"), BITS_012, _empty());
    }

    function test_RejectsEmptySignature() public {
        // An empty signature is never a skip (C-02).
        harness.__seedFundedJob(JOB_ID);
        vm.expectRevert();
        harness.transitionToTerminal(JOB_ID, OUTPUT_HASH, MINER, hex"", BITS_012, _empty());
    }

    // ── failJob: the quorum's word that no miner could answer ───────────────

    function test_JobFailMessageMatchesGo() public view {
        assertEq(harness.jobFailMessage(JOB_ID, 1), vm.parseJsonBytes32(fx, ".job_fail_message"), "failure message drifted from Go");
    }

    /// The quorum fails the job; the agent's callback is told why, with no answer.
    function test_QuorumFailsAJobAndTheCallbackIsTold() public {
        RecordingCallback cb = new RecordingCallback();
        harness.__seedFundedJobWithCallback(JOB_ID, address(cb));
        harness.failJob(JOB_ID, 1, _sig("job_fail_sig_012"), BITS_012);
        assertEq(uint256(harness.__jobState(JOB_ID)), uint256(DiamondStorage.JobState.Cancelled));
        assertTrue(cb.called(), "the callback is told");
        assertFalse(cb.lastOk());
        assertEq(cb.lastError(), "no miner answered");
        assertEq(cb.firstString(), "", "with no answer");
    }

    /// The sender cannot change the reason the quorum signed.
    function test_FailRejectsAChangedReason() public {
        harness.__seedFundedJob(JOB_ID);
        vm.expectRevert();
        harness.failJob(JOB_ID, 2, _sig("job_fail_sig_012"), BITS_012);
    }

    /// A resolution's signature cannot fail a job, nor a failure's resolve one.
    function test_FailureAndResolutionSignaturesDoNotCross() public {
        harness.__seedFundedJob(JOB_ID);
        vm.expectRevert();
        harness.failJob(JOB_ID, 1, _sig("job_sig_012_empty"), BITS_012);
        vm.expectRevert();
        harness.transitionToTerminal(JOB_ID, OUTPUT_HASH, MINER, _sig("job_fail_sig_012"), BITS_012, _empty());
    }

    function test_FailRejectsEmptySignatureAndBelowQuorum() public {
        harness.__seedFundedJob(JOB_ID);
        vm.expectRevert();
        harness.failJob(JOB_ID, 1, hex"", BITS_012);
        vm.expectRevert("below quorum threshold");
        harness.failJob(JOB_ID, 1, _sig("job_fail_sig_012"), 3);
    }

    function test_FailRejectsAStranger() public {
        harness.__seedFundedJob(JOB_ID);
        bytes memory sig = _sig("job_fail_sig_012");
        vm.prank(address(0xBEEF));
        vm.expectRevert("not authorized to resolve job");
        harness.failJob(JOB_ID, 1, sig, BITS_012);
    }

    /// An answered job cannot then fail, and a failed one cannot then be answered.
    function test_OnlyAFundedJobCanFailOrResolve() public {
        harness.__seedFundedJob(JOB_ID);
        harness.transitionToTerminal(JOB_ID, OUTPUT_HASH, MINER, _sig("job_sig_012_empty"), BITS_012, _empty());
        bytes memory failSig = _sig("job_fail_sig_012");
        vm.expectRevert("job not fundable");
        harness.failJob(JOB_ID, 1, failSig, BITS_012);

        harness.__seedFundedJob(JOB_ID);
        harness.failJob(JOB_ID, 1, failSig, BITS_012);
        bytes memory sig = _sig("job_sig_012_empty");
        vm.expectRevert("job not fundable");
        harness.transitionToTerminal(JOB_ID, OUTPUT_HASH, MINER, sig, BITS_012, _empty());
        vm.expectRevert("job not fundable");
        harness.failJob(JOB_ID, 1, failSig, BITS_012);
    }

    function test_FailRejectsAnUnknownReason() public {
        harness.__seedFundedJob(JOB_ID);
        harness.setBLSBypass(false, true);
        vm.expectRevert("unknown failure reason");
        harness.failJob(JOB_ID, 4, hex"", 0);
        vm.expectRevert("unknown failure reason");
        harness.failJob(JOB_ID, 0, hex"", 0);
        harness.failJob(JOB_ID, 2, hex"", 0);
        assertEq(uint256(harness.__jobState(JOB_ID)), uint256(DiamondStorage.JobState.Cancelled));
    }

    /// A callback burning all it is given cannot stop the refund.
    function test_BurningCallbackStillFailsWithQuorumAt800k() public {
        harness.__seedFundedJobWithCallback(JOB_ID, address(new BurnAllGasCallback()));
        bytes memory sig = _sig("job_fail_sig_012");
        harness.failJob{gas: 800_000}(JOB_ID, 1, sig, BITS_012);
        assertEq(uint256(harness.__jobState(JOB_ID)), uint256(DiamondStorage.JobState.Cancelled));
    }

    function test_BypassSkipsVerification() public {
        harness.__seedFundedJob(JOB_ID);
        harness.setBLSBypass(false, true);
        harness.transitionToTerminal(JOB_ID, OUTPUT_HASH, MINER, hex"", 0, _empty());
        assertEq(uint256(harness.__jobState(JOB_ID)), uint256(DiamondStorage.JobState.Terminal));
    }

    /// With a three-signer aggregate verified first, the node's fixed 800k gas
    /// still covers the callback's stipend and the rest, and a callback burning
    /// all it is given costs no more than that stipend.
    function test_BurningCallbackStillResolvesWithQuorumAt800k() public {
        harness.__seedFundedJobWithCallback(JOB_ID, address(new BurnAllGasCallback()));
        bytes memory sig = _sig("job_sig_012_empty"); // read before measuring
        OnChainData memory none = _empty();
        uint256 g = gasleft();
        harness.transitionToTerminal{gas: 800_000}(JOB_ID, OUTPUT_HASH, MINER, sig, BITS_012, none);
        uint256 used = g - gasleft();
        emit log_named_uint("gas, quorum resolution with a burning callback", used);
        assertEq(uint256(harness.__jobState(JOB_ID)), uint256(DiamondStorage.JobState.Terminal));
        assertLt(used, 700_000, "the quorum resolution plus at most the 300k stipend");
    }

    /// A transaction that could not give the callback its whole stipend is
    /// refused: otherwise a tight gas limit (or a gas estimate) starves the
    /// callback while the job still resolves.
    function test_TooLittleGasForTheCallbackReverts() public {
        harness.__seedFundedJobWithCallback(JOB_ID, address(new GasMeterCallback()));
        bytes memory sig = _sig("job_sig_012_empty");
        OnChainData memory none = _empty();
        vm.expectRevert(bytes("not enough gas for the callback"));
        harness.transitionToTerminal{gas: 500_000}(JOB_ID, OUTPUT_HASH, MINER, sig, BITS_012, none);
        assertEq(uint256(harness.__jobState(JOB_ID)), uint256(DiamondStorage.JobState.Funded));
    }

    /// At the least gas that resolves the job (what a gas estimate finds), a
    /// 2M stipend still reaches the callback whole: the guard leaves room for
    /// the 1/64 EIP-150 keeps back, not just the stipend.
    function test_AtTheLeastGasThatResolvesTheCallbackGetsItAll() public {
        GasMeterCallback cb = new GasMeterCallback();
        harness.__seedFundedJobWithCallback(JOB_ID, address(cb));
        harness.__setCallbackGas(2_000_000);
        bytes memory data = abi.encodeCall(
            harness.transitionToTerminal, (JOB_ID, OUTPUT_HASH, MINER, _sig("job_sig_012_empty"), BITS_012, _empty())
        );
        uint256 lo = 2_000_000;
        uint256 hi = 4_000_000;
        uint256 snap = vm.snapshotState();
        while (lo + 1 < hi) {
            uint256 mid = (lo + hi) / 2;
            (bool ok,) = address(harness).call{gas: mid}(data);
            vm.revertToState(snap);
            if (ok) hi = mid;
            else lo = mid;
        }
        (bool resolved,) = address(harness).call{gas: hi}(data);
        assertTrue(resolved);
        assertGt(cb.seen(), 1_990_000, "the callback got its 2M stipend at the least gas");
    }

    /// The same guard on a failed job's callback (LibJobOps.fail, reached
    /// through the library's delegatecall).
    function test_TooLittleGasForTheFailCallbackReverts() public {
        harness.__seedFundedJobWithCallback(JOB_ID, address(new GasMeterCallback()));
        bytes memory sig = _sig("job_fail_sig_012");
        vm.expectRevert(bytes("not enough gas for the callback"));
        harness.failJob{gas: 450_000}(JOB_ID, 1, sig, BITS_012);
        assertEq(uint256(harness.__jobState(JOB_ID)), uint256(DiamondStorage.JobState.Funded));
    }

    /// A callback with no code (a wallet, or a 7702 account that dropped its
    /// delegation) is skipped: the job still resolves, or fails, and settles.
    function test_ACallbackWithNoCodeStillResolves() public {
        harness.__seedFundedJobWithCallback(JOB_ID, address(0xC0FFEE));
        harness.transitionToTerminal(JOB_ID, OUTPUT_HASH, MINER, _sig("job_sig_012_empty"), BITS_012, _empty());
        assertEq(uint256(harness.__jobState(JOB_ID)), uint256(DiamondStorage.JobState.Terminal));
    }

    function test_ACallbackWithNoCodeStillFails() public {
        harness.__seedFundedJobWithCallback(JOB_ID, address(0xC0FFEE));
        harness.failJob(JOB_ID, 1, _sig("job_fail_sig_012"), BITS_012);
        assertEq(uint256(harness.__jobState(JOB_ID)), uint256(DiamondStorage.JobState.Cancelled));
    }

    /// A stipend raised past the genesis 300k (Sepolia: a callback storing an
    /// answer needs ~450k) reaches the callback whole.
    function test_ARaisedStipendReachesTheCallback() public {
        GasMeterCallback cb = new GasMeterCallback();
        harness.__seedFundedJobWithCallback(JOB_ID, address(cb));
        harness.__setCallbackGas(1_000_000);
        bytes memory sig = _sig("job_sig_012_empty");
        harness.transitionToTerminal{gas: 2_000_000}(JOB_ID, OUTPUT_HASH, MINER, sig, BITS_012, _empty());
        assertGt(cb.seen(), 990_000, "the callback got its 1M stipend");
        assertLe(cb.seen(), 1_000_000);
    }

    /// The miner's answer rides in `response`, so a resolution's calldata grows
    /// with it, and the transaction pays for that calldata out of its gas limit
    /// before anything executes. With a fixed 800k limit, a long answer plus a
    /// callback using its stipend ran out of gas: the job never resolved, every
    /// retry cost the node key its gas, and the miner was never paid.
    function test_LongAnswerStillResolvesAtTheNodesGasLimit() public {
        harness.__seedFundedJobWithCallback(JOB_ID, address(new BurnAllGasCallback()));
        OnChainData memory answer = _longAnswer();
        bytes memory sig = _sig("job_sig_012_long");
        bytes memory data =
            abi.encodeCall(harness.transitionToTerminal, (JOB_ID, OUTPUT_HASH, MINER, sig, BITS_012, answer));
        uint256 calldataGas;
        for (uint256 i = 0; i < data.length; i++) {
            calldataGas += data[i] == 0 ? 4 : 16;
        }
        // What is left to execute: the node's limit (settlement.jobResolutionGas)
        // less the transaction's base cost and its calldata.
        uint256 execution = 800_000 + 40 * data.length - 21_000 - calldataGas;
        harness.transitionToTerminal{gas: execution}(JOB_ID, OUTPUT_HASH, MINER, sig, BITS_012, answer);
        assertEq(uint256(harness.__jobState(JOB_ID)), uint256(DiamondStorage.JobState.Terminal));
    }
}
