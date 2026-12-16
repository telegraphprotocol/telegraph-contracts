// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";
import "../evm/libraries/LibParams.sol";

/// The economics that used to be constants (LibParams): genesis values until
/// the admin sets them, then the admin's, each within bounds.
contract ProtocolParamsTest is FlywheelFixture {
    function setUp() public override {
        super.setUp();
        _cutMinerRegistry();
        bytes4[] memory adminSel = new bytes4[](2);
        adminSel[0] = AdminFacet.setProtocolParams.selector;
        adminSel[1] = AdminFacet.protocolParams.selector;
        bytes4[] memory minerSel = new bytes4[](1);
        minerSel[0] = MinerRegistryFacet.MIN_PRICE_USDC.selector;
        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](2);
        cuts[0] = IDiamondCut.FacetCut(address(new AdminFacet()), IDiamondCut.FacetCutAction.Add, adminSel);
        cuts[1] = IDiamondCut.FacetCut(address(new MinerRegistryFacet()), IDiamondCut.FacetCutAction.Add, minerSel);
        IDiamondCut(diamond).diamondCut(cuts, address(0), "");
    }

    function _set(LibParams.Params memory p) internal {
        AdminFacet(diamond).setProtocolParams(p);
    }

    function _intents() internal pure returns (string[] memory list) {
        list = new string[](1);
        list[0] = "WEATHER_FORECAST";
    }

    function test_genesisValuesUntilSet() public view {
        LibParams.Params memory p = AdminFacet(diamond).protocolParams();
        assertEq(p.withdrawBlocks, 2);
        assertEq(p.withdrawFallback, 7 days);
        assertEq(p.jobCancelDelay, 1 hours);
        assertEq(p.jobCallbackGas, 300_000);
        assertEq(p.unbondPeriod, 21 days);
        assertEq(p.minerMinPriceUsdc, 10_000);
        assertEq(p.validatorMinStakeUsd, 0);
        assertEq(p.validatorBps, 2000);
        assertEq(p.evaluatorBps, 4000);
        assertEq(p.adapterBps, 3750);
        assertEq(MinerRegistryFacet(diamond).MIN_PRICE_USDC(), 10_000);
        assertEq(ValidatorRegistryFacet(diamond).validatorMinStake(), 1 ether);
    }

    function test_onlyTheOwner() public {
        LibParams.Params memory p = LibParams.defaults();
        vm.prank(keeper);
        vm.expectRevert("not the owner");
        AdminFacet(diamond).setProtocolParams(p);
    }

    function test_everyValueIsBounded() public {
        LibParams.Params memory p;
        string[9] memory why = [
            "withdrawBlocks out of bounds",
            "withdrawFallback out of bounds",
            "jobCancelDelay out of bounds",
            "jobCallbackGas out of bounds",
            "unbondPeriod out of bounds",
            "minerMinPriceUsdc out of bounds",
            "validatorMinStakeUsd out of bounds",
            "revenue split above 100%",
            "adapterBps out of bounds"
        ];
        for (uint256 i = 0; i < 9; i++) {
            p = LibParams.defaults();
            if (i == 0) p.withdrawBlocks = 1; // under the 2 an agent needs
            if (i == 1) p.withdrawFallback = 5 days; // under 2 blocks x 3 days
            if (i == 2) p.jobCancelDelay = 30 minutes; // under the genesis hour
            if (i == 3) p.jobCallbackGas = 2_000_001; // over the 2M cap
            if (i == 4) p.unbondPeriod = 1 days;
            if (i == 5) p.minerMinPriceUsdc = 0;
            if (i == 6) p.validatorMinStakeUsd = 20_000_000e6;
            if (i == 7) p.evaluatorBps = 8001;
            if (i == 8) p.adapterBps = 0;
            vm.expectRevert(bytes(why[i]));
            AdminFacet(diamond).setProtocolParams(p);
        }
    }

    /// AUDIT #4: setting params records their VERSION beside `set`, so a field
    /// a later upgrade appends can read its default until the owner sets it,
    /// instead of 0. Params stays in its own slots after the flag word.
    function test_setRecordsTheParamsVersion() public {
        assertEq(uint256(vm.load(diamond, LibParams.POSITION)), 0, "unset, version 0");
        LibParams.Params memory p = LibParams.defaults();
        p.withdrawBlocks = 3;
        p.withdrawFallback = 9 days;
        _set(p);
        assertEq(uint256(vm.load(diamond, LibParams.POSITION)), 1 | (uint256(LibParams.VERSION) << 8), "set, version");
        assertEq(uint32(uint256(vm.load(diamond, bytes32(uint256(LibParams.POSITION) + 1)))), 3, "withdrawBlocks starts slot 1");
        assertEq(AdminFacet(diamond).protocolParams().withdrawFallback, 9 days);
    }

    /// Up to 2M: Sepolia's storage pricing put a callback storing an answer
    /// at ~450k, past the genesis 300k.
    function test_callbackGasCanBeRaisedTo2M() public {
        LibParams.Params memory p = LibParams.defaults();
        p.jobCallbackGas = 2_000_000;
        _set(p);
        assertEq(AdminFacet(diamond).protocolParams().jobCallbackGas, 2_000_000);
    }

    /// withdrawBlocks is unused under the ledger; withdrawFallback still sets the fallback.
    function test_withdrawalWaitFollowsTheParams() public {
        LibParams.Params memory p = LibParams.defaults();
        p.withdrawFallback = 10 days;
        _set(p);
        _deposit(10 * USDC);
        vm.prank(agent);
        LedgerFacet(diamond).requestWithdraw(1 * USDC);
        (, uint256 unlockTime) = LedgerFacet(diamond).pendingWithdrawal(agent);
        assertEq(unlockTime, block.timestamp + 10 days);
    }

    function test_minerFloorFollowsTheParams() public {
        LibParams.Params memory p = LibParams.defaults();
        p.minerMinPriceUsdc = 50_000;
        _set(p);
        assertEq(MinerRegistryFacet(diamond).MIN_PRICE_USDC(), 50_000);
        vm.expectRevert("MinerRegistryFacet: below min floor");
        MinerRegistryFacet(diamond)
            .registerMiner("https://m.example/y", keccak256("y"), address(0xFEE), 10_000, _intents());
        MinerRegistryFacet(diamond)
            .registerMiner("https://m.example/y", keccak256("y"), address(0xFEE), 50_000, _intents());
    }

    function test_jobCancelDelayFollowsTheParams() public {
        LibParams.Params memory p = LibParams.defaults();
        p.jobCancelDelay = 2 hours;
        _set(p);
        JobFacet(diamond).setJobBasePrice(1 * USDC);
        _fundWallet(10 * USDC);
        OnChainData memory empty;
        vm.prank(agent);
        uint256 jobId = JobFacet(diamond).createJob(keccak256("WEATHER_FORECAST"), empty, address(0));
        vm.warp(block.timestamp + 119 minutes);
        vm.prank(agent);
        vm.expectRevert("job cancel lock");
        JobFacet(diamond).cancelJob(jobId);
        vm.warp(block.timestamp + 1 minutes);
        vm.prank(agent);
        JobFacet(diamond).cancelJob(jobId);
    }

}
