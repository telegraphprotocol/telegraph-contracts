// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";
import "../evm/facets/WalletFacet.sol";
import "../evm/test/SubnetTestApp.sol";

/// A job callback that spends every unit of gas it is given.
contract GasBurner {
    function subnetMessage(uint256, bool, OnChainData calldata, string calldata) external pure {
        while (true) {}
    }
}

/// A direct job's resolution is a node-key transaction the Gas Subsidy Pool
/// refunds. The agent's callback runs inside it, so its gas is the pool's too.
contract JobCallbackGasTest is FlywheelFixture {
    function setUp() public override {
        super.setUp();
        bytes4[] memory sel = new bytes4[](1);
        sel[0] = WalletFacet.setGasRefundMaxPrice.selector;
        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](1);
        cuts[0] = IDiamondCut.FacetCut(address(new WalletFacet()), IDiamondCut.FacetCutAction.Add, sel);
        IDiamondCut(diamond).diamondCut(cuts, address(0), "");
        WalletFacet(payable(diamond)).fundGasSubsidyPool{value: 1 ether}();
        vm.deal(keeper, 1 ether);
        WalletFacet(payable(diamond)).setGasRefundMaxPrice(100 gwei);
        JobFacet(diamond).setJobBasePrice(1 * USDC); // DeployProd's mainnet price
        _fundWallet(10 * USDC);
    }

    /// Gas the pool refunds for resolving one job, at the node's fixed 800k limit.
    function _poolGas(address callback) internal returns (uint256) {
        OnChainData memory none;
        vm.prank(agent);
        uint256 jobId = JobFacet(diamond).createJob(keccak256("WEATHER_CHECK"), none, callback);
        uint256 before = WalletFacet(payable(diamond)).gasSubsidyPoolBalance();
        vm.txGasPrice(1 gwei);
        vm.prank(keeper);
        JobFacet(diamond).transitionToTerminal{gas: 800_000}(jobId, keccak256("out"), payoutA, hex"", 0, none);
        return (before - WalletFacet(payable(diamond)).gasSubsidyPoolBalance()) / 1 gwei;
    }

    /// The node sends every resolution with a fixed 800k gas (ResolveJobs). A
    /// callback that burned all it was given left too little for the rest of
    /// the resolution, which then ran out of gas and reverted: the job could
    /// never resolve, each retry cost the node key 800k gas, and after an hour
    /// the agent cancelled for a full refund with the answer already public
    /// in the reverted calldata. The callback gets a fixed stipend instead.
    function test_burningCallbackCannotBlockTheResolution() public {
        uint256 plain = _poolGas(address(0));
        uint256 burned = _poolGas(address(new GasBurner()));
        emit log_named_uint("pool gas, job without callback", plain);
        emit log_named_uint("pool gas, callback burning its stipend", burned);
        assertEq(RevenueFacet(diamond).pendingJobUSDC(), 2 * USDC, "both jobs resolved, both miners queued");
        assertLe(burned, plain + 300_000 + 5_000, "a callback costs the pool at most its stipend");
    }

    function test_callbackStillRuns() public {
        SubnetTestApp app = new SubnetTestApp();
        _poolGas(address(app));
        assertEq(app.callCount(), 1);
    }

    /// F-A2 (beta 3, jobs 64-66): a callback over its stipend was dropped with
    /// no log; the job read Terminal and nobody knew the agent was not told.
    function test_aFailedCallbackIsLogged() public {
        OnChainData memory none;
        address burner = address(new GasBurner());
        vm.prank(agent);
        uint256 jobId = JobFacet(diamond).createJob(keccak256("WEATHER_CHECK"), none, burner);
        vm.expectEmit(address(diamond));
        emit JobFacet.JobCallbackFailed(jobId);
        vm.prank(keeper);
        JobFacet(diamond).transitionToTerminal{gas: 800_000}(jobId, keccak256("out"), payoutA, hex"", 0, none);
    }

    /// The failure message to a callback is logged the same way.
    function test_aFailedCallbackOnFailJobIsLogged() public {
        OnChainData memory none;
        address burner = address(new GasBurner());
        vm.prank(agent);
        uint256 jobId = JobFacet(diamond).createJob(keccak256("WEATHER_CHECK"), none, burner);
        vm.expectEmit(address(diamond));
        emit JobFacet.JobCallbackFailed(jobId);
        vm.prank(keeper);
        JobFacet(diamond).failJob{gas: 800_000}(jobId, 1, hex"", 0);
    }

    /// A callback that runs logs nothing extra.
    function test_aWorkingCallbackLogsNoFailure() public {
        SubnetTestApp app = new SubnetTestApp();
        vm.recordLogs();
        _poolGas(address(app));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; i++) {
            assertTrue(logs[i].topics[0] != keccak256("JobCallbackFailed(uint256)"), "no failure logged");
        }
    }
}
