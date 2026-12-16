// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./PrivilegedRoles.t.sol";

/// Audit M4: the owner's economic setters stop at a bound the owner can move
/// (LibBounds), on a DeployProd diamond.
contract ParamBoundsTest is Test {
    address internal owner = address(0x0A11CE);
    address internal diamond;

    event ParamBoundsSet(
        uint256 maxDemandMultiplierBps, uint256 maxGasRefundPrice, uint256 maxJobBasePrice, uint256 minMinerBps
    );

    function setUp() public {
        ProdDiamondBuilder b = new ProdDiamondBuilder();
        diamond = b.build(owner);
        IDiamondCut.FacetCut[] memory c = b.pricingCut();
        vm.prank(owner);
        IDiamondCut(diamond).diamondCut(c, address(0), "");
    }

    function _bounds(uint256 demand, uint256 refund, uint256 job, uint256 miner) internal {
        vm.prank(owner);
        AdminFacet(diamond).setParamBounds(demand, refund, job, miner);
    }

    function test_defaults() public view {
        (uint256 m, uint256 g, uint256 j, uint256 s) = AdminFacet(diamond).paramBounds();
        assertEq(m, 100_000, "10x");
        assertEq(g, 1_000 gwei);
        assertEq(j, 100e6, "100 USDC");
        assertEq(s, 2_000, "20% to miners");
    }

    function test_demandMultiplierBounded() public {
        uint256[4] memory t = [uint256(1000), 10000, 100000, 1000000];
        uint256[4] memory m = [uint256(15000), 25000, 50000, 100000]; // beta 3's tiers fit
        vm.prank(owner);
        PricingFacet(diamond).setDemandTiers(t, m);
        m[3] = 100_001;
        vm.prank(owner);
        vm.expectRevert("multiplier above the bound");
        PricingFacet(diamond).setDemandTiers(t, m);
        _bounds(200_000, 1_000 gwei, 100e6, 2_000);
        vm.prank(owner);
        PricingFacet(diamond).setDemandTiers(t, m);
        assertEq(PricingFacet(diamond).getDemandMultiplier(1_000_000), 100_001);
    }

    function test_gasRefundMaxPriceBounded() public {
        vm.startPrank(owner);
        WalletFacet(payable(diamond)).setGasRefundMaxPrice(1_000 gwei);
        vm.expectRevert("max gas price above the bound");
        WalletFacet(payable(diamond)).setGasRefundMaxPrice(1_000 gwei + 1);
        vm.stopPrank();
        _bounds(100_000, 2_000 gwei, 100e6, 2_000);
        vm.prank(owner);
        WalletFacet(payable(diamond)).setGasRefundMaxPrice(1_000 gwei + 1);
        assertEq(WalletFacet(payable(diamond)).gasRefundMaxPrice(), 1_000 gwei + 1);
    }

    function test_jobBasePriceBounded() public {
        vm.startPrank(owner);
        JobFacet(diamond).setJobBasePrice(100e6);
        vm.expectRevert("job price above the bound");
        JobFacet(diamond).setJobBasePrice(100e6 + 1);
        vm.stopPrank();
        _bounds(100_000, 1_000 gwei, 500e6, 2_000);
        vm.prank(owner);
        JobFacet(diamond).setJobBasePrice(100e6 + 1);
        assertEq(JobFacet(diamond).getJobBasePrice(), 100e6 + 1);
    }

    function test_minerShareBounded() public {
        LibParams.Params memory p = LibParams.defaults();
        p.validatorBps = 4_000;
        p.evaluatorBps = 4_000; // miners 20%: at the bound
        vm.prank(owner);
        AdminFacet(diamond).setProtocolParams(p);
        p.evaluatorBps = 4_001;
        vm.prank(owner);
        vm.expectRevert("miner share below the bound");
        AdminFacet(diamond).setProtocolParams(p);
        _bounds(100_000, 1_000 gwei, 100e6, 0);
        vm.prank(owner);
        AdminFacet(diamond).setProtocolParams(p);
        assertEq(AdminFacet(diamond).protocolParams().evaluatorBps, 4_001);
    }

    function test_setParamBounds_ownerOnlyLoggedAndInRange() public {
        vm.prank(address(0xBAD));
        vm.expectRevert("not the owner");
        AdminFacet(diamond).setParamBounds(100_000, 1, 1, 0);
        vm.prank(owner);
        vm.expectRevert("bounds out of range");
        AdminFacet(diamond).setParamBounds(9_999, 1, 1, 0); // a bound under 1x would refuse every tier
        vm.prank(owner);
        vm.expectRevert("bounds out of range");
        AdminFacet(diamond).setParamBounds(100_000, 1, 1, 10_001);
        vm.expectEmit(false, false, false, true, diamond);
        emit ParamBoundsSet(10_000, 0, 0, 10_000);
        _bounds(10_000, 0, 0, 10_000);
        (uint256 m, uint256 g, uint256 j, uint256 s) = AdminFacet(diamond).paramBounds();
        assertEq(m + g + j + s, 20_000, "zero is a real bound once set");
    }
}
