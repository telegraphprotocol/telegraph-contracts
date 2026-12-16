// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "../evm/facets/MinerRegistryFacet.sol";
import "../evm/facets/MinerRequalifyFacet.sol";
import "../evm/facets/AdminFacet.sol";
import "../evm/facets/core/Diamond.sol";
import "../evm/facets/core/DiamondLoupeFacet.sol";
import "../evm/interfaces/diamond/IDiamondCut.sol";
import "../evm/interfaces/diamond/IDiamondLoupe.sol";
import "../script/AddMinerRequalifyFacet.s.sol";

/// The live Sepolia case: MinerRegistryFacet routed without requalifyMiner, then MinerRequalifyFacet added.
contract MinerRequalifyFacetTest is Test {
    event MinerRequalified(uint256 indexed registrationId, address indexed miner, string intent);

    address internal diamond;
    MinerRegistryFacet internal reg;
    address internal registryFacet;
    address internal requalifyFacet;
    address internal miner = address(0x1111);
    address internal other = address(0x2222);

    function setUp() public {
        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](3);
        bytes4[] memory l = new bytes4[](1);
        l[0] = DiamondLoupeFacet.facetAddress.selector;
        cuts[0] = IDiamondCut.FacetCut(address(new DiamondLoupeFacet()), IDiamondCut.FacetCutAction.Add, l);
        bytes4[] memory a = new bytes4[](3);
        (a[0], a[1], a[2]) =
        (AdminFacet.initializeDiamond.selector, AdminFacet.owner.selector, AdminFacet.diamondCut.selector);
        cuts[1] = IDiamondCut.FacetCut(address(new AdminFacet()), IDiamondCut.FacetCutAction.Add, a);
        bytes4[] memory m = new bytes4[](5);
        (m[0], m[1], m[2], m[3], m[4]) =
        (
            MinerRegistryFacet.registerMiner.selector,
            MinerRegistryFacet.deregisterMiner.selector,
            MinerRegistryFacet.closeMigration.selector,
            MinerRegistryFacet.getMiner.selector,
            MinerRegistryFacet.minerCount.selector
        );
        registryFacet = address(new MinerRegistryFacet());
        cuts[2] = IDiamondCut.FacetCut(registryFacet, IDiamondCut.FacetCutAction.Add, m);
        diamond = address(new Diamond(cuts, Diamond.DiamondArgs({owner: address(this)})));
        AdminFacet(diamond).initializeDiamond("ETH", 1, "Telegraph", "MSG", address(0), 1 ether);
        reg = MinerRegistryFacet(diamond);
        reg.closeMigration();

        bytes4[] memory s = new bytes4[](1);
        s[0] = MinerRequalifyFacet.requalifyMiner.selector;
        IDiamondCut.FacetCut[] memory add = new IDiamondCut.FacetCut[](1);
        requalifyFacet = address(new MinerRequalifyFacet());
        add[0] = IDiamondCut.FacetCut(requalifyFacet, IDiamondCut.FacetCutAction.Add, s);
        IDiamondCut(diamond).diamondCut(add, address(0), "");
    }

    function _register() internal returns (uint256) {
        string[] memory intents = new string[](2);
        (intents[0], intents[1]) = ("VESSEL_TELEMETRY_VERIFY_GENERAL", "LIVE_PORT_CONGESTION_GENERAL");
        vm.prank(miner);
        return reg.registerMiner("ipfs://m", keccak256("m"), address(0xFEE), 10_000, intents);
    }

    function test_sameSelectorAndEventAsMinerRegistryFacet() public pure {
        assertEq(MinerRequalifyFacet.requalifyMiner.selector, MinerRegistryFacet.requalifyMiner.selector);
        assertEq(MinerRequalifyFacet.requalifyMiner.selector, bytes4(0x84175488));
        assertEq(MinerRequalifyFacet.MinerRequalified.selector, MinerRegistryFacet.MinerRequalified.selector);
    }

    function test_ownerEmitsFromTheDiamond() public {
        uint256 id = _register();
        vm.expectEmit(true, true, false, true, diamond);
        emit MinerRequalified(id, miner, "LIVE_PORT_CONGESTION_GENERAL");
        vm.prank(miner);
        MinerRequalifyFacet(diamond).requalifyMiner(id, "LIVE_PORT_CONGESTION_GENERAL");
    }

    function test_notOwnerReverts() public {
        uint256 id = _register();
        vm.expectRevert(bytes("MinerRegistryFacet: not the owner"));
        vm.prank(other);
        MinerRequalifyFacet(diamond).requalifyMiner(id, "LIVE_PORT_CONGESTION_GENERAL");
    }

    function test_unknownRegistrationReverts() public {
        vm.expectRevert(bytes("MinerRegistryFacet: not the owner"));
        vm.prank(miner);
        MinerRequalifyFacet(diamond).requalifyMiner(999, "LIVE_PORT_CONGESTION_GENERAL");
    }

    function test_inactiveReverts() public {
        uint256 id = _register();
        vm.prank(miner);
        reg.deregisterMiner(id);
        vm.expectRevert(bytes("MinerRegistryFacet: registration not active"));
        vm.prank(miner);
        MinerRequalifyFacet(diamond).requalifyMiner(id, "LIVE_PORT_CONGESTION_GENERAL");
    }

    function test_undeclaredIntentReverts() public {
        uint256 id = _register();
        vm.expectRevert(bytes("MinerRegistryFacet: intent not declared"));
        vm.prank(miner);
        MinerRequalifyFacet(diamond).requalifyMiner(id, "LIVE_PORT_CONGESTION");
    }

    /// A later full upgrade: Replace 0x84175488 onto MinerRegistryFacet; the event still comes from the diamond.
    function test_replaceOntoMinerRegistryFacet() public {
        uint256 id = _register();
        assertEq(IDiamondLoupe(diamond).facetAddress(0x84175488), requalifyFacet);
        bytes4[] memory s = new bytes4[](1);
        s[0] = 0x84175488;
        IDiamondCut.FacetCut[] memory rep = new IDiamondCut.FacetCut[](1);
        rep[0] = IDiamondCut.FacetCut(registryFacet, IDiamondCut.FacetCutAction.Replace, s);
        IDiamondCut(diamond).diamondCut(rep, address(0), "");
        assertEq(IDiamondLoupe(diamond).facetAddress(0x84175488), registryFacet, "selector moved");
        vm.expectEmit(true, true, false, true, diamond);
        emit MinerRequalified(id, miner, "LIVE_PORT_CONGESTION_GENERAL");
        vm.prank(miner);
        reg.requalifyMiner(id, "LIVE_PORT_CONGESTION_GENERAL");
    }

    function test_scriptLayoutCheckPassesOnARecord() public {
        uint256 id = _register();
        new AddMinerRequalifyFacet().checkLayout(diamond, id);
        vm.prank(miner);
        reg.deregisterMiner(id);
        new AddMinerRequalifyFacet().checkLayout(diamond, id); // inactive: still the same slots
    }

    function test_scriptLayoutCheckRefusesAnEmptyRecord() public {
        AddMinerRequalifyFacet script = new AddMinerRequalifyFacet();
        vm.expectRevert(bytes("AddMinerRequalifyFacet: no record to check"));
        script.checkLayout(diamond, 999);
    }
}
