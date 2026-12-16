// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";
import "../evm/facets/WalletFacet.sol";

/// The 24h volume push is a node-key duty like settlement, so the Gas Subsidy
/// Pool refunds it the same way: only the node key, at most at the owner's
/// price cap, never more than the duty cost.
contract DutyRefundsTest is FlywheelFixture {
    function setUp() public override {
        super.setUp();
        bytes4[] memory sel = new bytes4[](2);
        sel[0] = WalletFacet.setGasRefundMaxPrice.selector;
        sel[1] = WalletFacet.gasRefundMaxPrice.selector;
        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](1);
        cuts[0] = IDiamondCut.FacetCut(address(new WalletFacet()), IDiamondCut.FacetCutAction.Add, sel);
        IDiamondCut(diamond).diamondCut(cuts, address(0), "");
        WalletFacet(payable(diamond)).fundGasSubsidyPool{value: 1 ether}();
        vm.deal(keeper, 1 ether); // a live key: no EIP-161 account creation in the refund
        vm.deal(owner, 1 ether);
        WalletFacet(payable(diamond)).setGasRefundMaxPrice(100 gwei);
    }

    function test_volumePushIsRefundedOnlyToTheNodeKey() public {
        bytes32[] memory ids = new bytes32[](2);
        uint256[] memory vols = new uint256[](2);
        ids[0] = keccak256("WEATHER_FORECAST");
        ids[1] = keccak256("STOCK_PRICE");
        vols[0] = 120;
        vols[1] = 7;

        PricingFacet(diamond).setVolumeOracle(keeper);
        vm.cool(diamond);
        vm.txGasPrice(10 gwei);
        uint256 before = keeper.balance;
        vm.startStateDiffRecording();
        vm.prank(keeper);
        PricingFacet(diamond).setIntentVolumes(ids, vols);
        uint256 refund = keeper.balance - before;
        uint256 cost = _netCost(10 gwei);
        assertGt(refund, 0, "the node key's volume push is refunded");
        assertLe(refund, cost, "refund exceeds what the push cost");

        // A separate volume oracle is not the node key: it pays its own gas.
        address other = address(0x0FAC1E);
        vm.deal(other, 1 ether);
        PricingFacet(diamond).setVolumeOracle(other);
        before = other.balance;
        vm.prank(other);
        PricingFacet(diamond).setIntentVolumes(ids, vols);
        assertEq(other.balance, before);
    }

    /// A 0 pushed over a set volume empties its slot. EIP-3529 already hands
    /// that gas back to the sender, so the pool leaves it out.
    function test_volumeZerosAreNeverOverpaid() public {
        bytes32[] memory ids = new bytes32[](4);
        uint256[] memory vols = new uint256[](4);
        for (uint256 i = 0; i < 4; i++) {
            ids[i] = keccak256(abi.encode("INTENT", i));
            vols[i] = 100 + i;
        }
        PricingFacet(diamond).setVolumeOracle(keeper);
        vm.prank(keeper);
        PricingFacet(diamond).setIntentVolumes(ids, vols);

        uint256[] memory zeros = new uint256[](4);
        vm.cool(diamond);
        vm.txGasPrice(10 gwei);
        uint256 before = keeper.balance;
        vm.startStateDiffRecording();
        vm.prank(keeper);
        PricingFacet(diamond).setIntentVolumes(ids, zeros);
        uint256 refund = keeper.balance - before;
        uint256 cost = _netCost(10 gwei);
        assertGt(refund, 0);
        assertLe(refund, cost, "refund exceeds what clearing the volumes cost");
        bytes memory data = abi.encodeCall(PricingFacet.setIntentVolumes, (ids, zeros));
        assertGe(refund, _refundFloor(cost, data, 10 gwei), "clearing the volumes is refunded below its designed cost");
    }

    /// A repeated id could write a volume and put it back in one call: gas the
    /// EVM hands back (EIP-2200) that the pool would pay again. Refused.
    function test_volumePushRefusesARepeatedIntent() public {
        bytes32[] memory one = new bytes32[](1);
        uint256[] memory seven = new uint256[](1);
        one[0] = keccak256("A");
        seven[0] = 7;
        PricingFacet(diamond).setVolumeOracle(keeper);
        vm.prank(keeper);
        PricingFacet(diamond).setIntentVolumes(one, seven);

        bytes32[] memory ids = new bytes32[](2);
        uint256[] memory vols = new uint256[](2);
        ids[0] = one[0];
        ids[1] = one[0];
        vols[0] = 8;
        vols[1] = 7;
        vm.txGasPrice(10 gwei);
        vm.prank(keeper);
        vm.expectRevert(bytes("repeated intent id"));
        PricingFacet(diamond).setIntentVolumes(ids, vols);

        // A later call in the same transaction may name the intent again.
        vm.prank(keeper);
        PricingFacet(diamond).setIntentVolumes(one, seven);
        assertEq(PricingFacet(diamond).getIntentVolume(one[0]), 7);
    }
}
