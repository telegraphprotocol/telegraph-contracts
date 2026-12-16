// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "../evm/facets/core/Diamond.sol";
import "../evm/facets/AdminFacet.sol";
import "../evm/facets/PricingFacet.sol";

contract PricingFacetTest is Test {
    Diamond diamond;
    AdminFacet adminFacet;
    PricingFacet pricing;
    address deployer;
    address alice;

    function setUp() public {
        deployer = address(this);
        alice = makeAddr("alice");

        adminFacet = new AdminFacet();
        pricing = new PricingFacet();

        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](2);

        bytes4[] memory adminSels = new bytes4[](1);
        adminSels[0] = AdminFacet.diamondCut.selector;
        cuts[0] = IDiamondCut.FacetCut({
            facetAddress: address(adminFacet),
            action: IDiamondCut.FacetCutAction.Add,
            functionSelectors: adminSels
        });

        bytes4[] memory pricingSels = new bytes4[](10);
        pricingSels[0] = PricingFacet.setDemandTiers.selector;
        pricingSels[1] = PricingFacet.getDemandMultiplier.selector;
        pricingSels[2] = PricingFacet.getSignalPrice.selector;
        pricingSels[3] = PricingFacet.getDemandTiers.selector;
        pricingSels[4] = PricingFacet.setIntentVolumes.selector;
        pricingSels[5] = PricingFacet.getIntentVolume.selector;
        pricingSels[6] = PricingFacet.setVolumeOracle.selector;
        pricingSels[7] = PricingFacet.volumeOracle.selector;
        pricingSels[8] = PricingFacet.getIntentMultiplier.selector;
        pricingSels[9] = PricingFacet.getIntentSignalPrice.selector;
        cuts[1] = IDiamondCut.FacetCut({
            facetAddress: address(pricing),
            action: IDiamondCut.FacetCutAction.Add,
            functionSelectors: pricingSels
        });

        Diamond.DiamondArgs memory args = Diamond.DiamondArgs({owner: deployer});
        diamond = new Diamond(cuts, args);
    }

    function testDefaultDemandMultiplier() public view {
        uint256 mult = PricingFacet(address(diamond)).getDemandMultiplier(0);
        assertEq(mult, 10000);
    }

    function testSetDemandTiers() public {

        uint256[4] memory thresholds = [uint256(1000), 10000, 100000, 1000000];
        uint256[4] memory multipliers = [uint256(15000), 25000, 50000, 100000];

        PricingFacet(address(diamond)).setDemandTiers(thresholds, multipliers);

        (uint256[4] memory t, uint256[4] memory m) = PricingFacet(address(diamond)).getDemandTiers();
        assertEq(t[0], 1000);
        assertEq(t[1], 10000);
        assertEq(m[0], 15000);
        assertEq(m[1], 25000);
        assertEq(m[3], 100000);
    }

    function testDemandMultiplierTiers() public {

        uint256[4] memory thresholds = [uint256(1000), 10000, 100000, 1000000];
        uint256[4] memory multipliers = [uint256(15000), 25000, 50000, 100000];
        PricingFacet(address(diamond)).setDemandTiers(thresholds, multipliers);

        // Tier 0: below 1000 -> 1.0x base (10000 bps)
        assertEq(PricingFacet(address(diamond)).getDemandMultiplier(0), 10000);
        assertEq(PricingFacet(address(diamond)).getDemandMultiplier(500), 10000);
        assertEq(PricingFacet(address(diamond)).getDemandMultiplier(999), 10000);

        // Tier 1: 1000-9999 -> 1.5x (15000 bps)
        assertEq(PricingFacet(address(diamond)).getDemandMultiplier(1000), 15000);
        assertEq(PricingFacet(address(diamond)).getDemandMultiplier(5000), 15000);
        assertEq(PricingFacet(address(diamond)).getDemandMultiplier(9999), 15000);

        // Tier 2: 10000-99999 -> 2.5x (25000 bps)
        assertEq(PricingFacet(address(diamond)).getDemandMultiplier(10000), 25000);
        assertEq(PricingFacet(address(diamond)).getDemandMultiplier(50000), 25000);

        // Tier 3: 100000-999999 -> 5.0x (50000 bps)
        assertEq(PricingFacet(address(diamond)).getDemandMultiplier(100000), 50000);
        assertEq(PricingFacet(address(diamond)).getDemandMultiplier(500000), 50000);

        // Tier 4: 1000000+ -> 10.0x (100000 bps)
        assertEq(PricingFacet(address(diamond)).getDemandMultiplier(1000000), 100000);
        assertEq(PricingFacet(address(diamond)).getDemandMultiplier(50000000), 100000);
    }

    function testSignalPrice() public {

        uint256[4] memory thresholds = [uint256(1000), 10000, 100000, 1000000];
        uint256[4] memory multipliers = [uint256(15000), 25000, 50000, 100000];
        PricingFacet(address(diamond)).setDemandTiers(thresholds, multipliers);

        // Base price: 10000 (0.01 USDC), volume 0 -> 1.0x -> 10000
        uint256 price = PricingFacet(address(diamond)).getSignalPrice(10000, 0);
        assertEq(price, 10000);

        // Base price: 10000, volume 5000 -> 1.5x -> 15000
        price = PricingFacet(address(diamond)).getSignalPrice(10000, 5000);
        assertEq(price, 15000);

        // Base price: 10000, volume 50000 -> 2.5x -> 25000
        price = PricingFacet(address(diamond)).getSignalPrice(10000, 50000);
        assertEq(price, 25000);

        // Base price: 10000, volume 200000 -> 5.0x -> 50000
        price = PricingFacet(address(diamond)).getSignalPrice(10000, 200000);
        assertEq(price, 50000);

        // Base price: 10000, volume 2000000 -> 10.0x -> 100000
        price = PricingFacet(address(diamond)).getSignalPrice(10000, 2000000);
        assertEq(price, 100000);
    }

    function _setOracle(address oracle) internal {
        PricingFacet(address(diamond)).setVolumeOracle(oracle);
    }

    function testSetIntentVolumes() public {
        _setOracle(address(this));

        bytes32[] memory ids = new bytes32[](2);
        ids[0] = keccak256("CHAT_COMPLETION");
        ids[1] = keccak256("WEATHER_CHECK");

        uint256[] memory vols = new uint256[](2);
        vols[0] = 5000;
        vols[1] = 100;

        PricingFacet(address(diamond)).setIntentVolumes(ids, vols);

        assertEq(PricingFacet(address(diamond)).getIntentVolume(ids[0]), 5000);
        assertEq(PricingFacet(address(diamond)).getIntentVolume(ids[1]), 100);
    }

    function testSetVolumeOracleRecorded() public {
        _setOracle(alice);
        assertEq(PricingFacet(address(diamond)).volumeOracle(), alice);
    }

    function testSetIntentVolumesRevertsForNonOracle() public {
        _setOracle(alice); // oracle is alice, not this test contract

        bytes32[] memory ids = new bytes32[](1);
        ids[0] = keccak256("CHAT_COMPLETION");
        uint256[] memory vols = new uint256[](1);
        vols[0] = 5000;

        vm.expectRevert("not volume oracle");
        PricingFacet(address(diamond)).setIntentVolumes(ids, vols);
    }

    // The key regression guard for the automated feed: the oracle must be able to
    // push volumes repeatedly without the owner.
    function testSetIntentVolumesRepeatableWithoutReauth() public {
        _setOracle(address(this));

        bytes32[] memory ids = new bytes32[](1);
        ids[0] = keccak256("CHAT_COMPLETION");
        uint256[] memory vols = new uint256[](1);

        vols[0] = 1000;
        PricingFacet(address(diamond)).setIntentVolumes(ids, vols);
        assertEq(PricingFacet(address(diamond)).getIntentVolume(ids[0]), 1000);

        // Second push in the same session, under the volumeOracle gate.
        vols[0] = 12345;
        PricingFacet(address(diamond)).setIntentVolumes(ids, vols);
        assertEq(PricingFacet(address(diamond)).getIntentVolume(ids[0]), 12345);
    }

    function testSetVolumeOracleRevertsForNonOwner() public {
        vm.prank(alice);
        vm.expectRevert("not the owner");
        PricingFacet(address(diamond)).setVolumeOracle(alice);
    }

    // The authoritative views x402/WS read off-chain: multiplier + demand-adjusted
    // price derived from the SAME stored volume the job path uses — so every path
    // charges floor × multiplier identically.
    function testIntentMultiplierAndSignalPrice() public {
        PricingFacet(address(diamond)).setDemandTiers(
            [uint256(1000), 10000, 100000, 1000000],
            [uint256(15000), 25000, 50000, 100000]
        );
        _setOracle(address(this));

        bytes32 intent = keccak256("CHAT_COMPLETION");
        bytes32[] memory ids = new bytes32[](1);
        ids[0] = intent;
        uint256[] memory vols = new uint256[](1);
        vols[0] = 50000; // tier2 → 2.5x
        PricingFacet(address(diamond)).setIntentVolumes(ids, vols);

        assertEq(PricingFacet(address(diamond)).getIntentMultiplier(intent), 25000, "2.5x from stored volume");
        assertEq(PricingFacet(address(diamond)).getIntentSignalPrice(intent, 10000), 25000, "floor 0.01 x 2.5x");
        // Unknown intent → volume 0 → 1x → floor unchanged (no surprise uplift).
        assertEq(PricingFacet(address(diamond)).getIntentSignalPrice(keccak256("UNKNOWN"), 10000), 10000, "1x floor");
    }

    function testRevertNonOwnerSetTiers() public {
        vm.prank(alice);
        vm.expectRevert();
        PricingFacet(address(diamond)).setDemandTiers(
            [uint256(1000), 10000, 100000, 1000000],
            [uint256(15000), 25000, 50000, 100000]
        );
    }

    function testRevertNonAscendingThresholds() public {

        uint256[4] memory badThresholds = [uint256(10000), 1000, 100000, 1000000];
        uint256[4] memory multipliers = [uint256(15000), 25000, 50000, 100000];

        vm.expectRevert("thresholds not ascending");
        PricingFacet(address(diamond)).setDemandTiers(badThresholds, multipliers);
    }

    function testRevertMultiplierBelow1x() public {

        uint256[4] memory thresholds = [uint256(1000), 10000, 100000, 1000000];
        uint256[4] memory badMultipliers = [uint256(9999), 25000, 50000, 100000];

        vm.expectRevert("multiplier below 1x");
        PricingFacet(address(diamond)).setDemandTiers(thresholds, badMultipliers);
    }
}