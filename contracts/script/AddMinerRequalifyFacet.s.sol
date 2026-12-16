// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Script.sol";
import "forge-std/console.sol";
import "../evm/interfaces/diamond/IDiamondCut.sol";
import "../evm/interfaces/diamond/IDiamondLoupe.sol";
import "../evm/libraries/DiamondStorage.sol";
import "../evm/facets/MinerRegistryFacet.sol";
import "../evm/facets/MinerRequalifyFacet.sol";
import "./UpgradeGuard.sol";

/// Owner only: DIAMOND_ADDRESS=… PRIVATE_KEY=… [LAYOUT_CHECK_ID=…] forge script … --broadcast --skip-simulation --gas-estimate-multiplier 110
contract AddMinerRequalifyFacet is Script, UpgradeGuard {
    function run() external returns (address facet) {
        address diamond = vm.envAddress("DIAMOND_ADDRESS");
        refuseUnsafe(diamond);
        bytes4 sel = MinerRequalifyFacet.requalifyMiner.selector;
        require(sel == MinerRegistryFacet.requalifyMiner.selector, "AddMinerRequalifyFacet: selector drift");
        require(IDiamondLoupe(diamond).facetAddress(sel) == address(0), "AddMinerRequalifyFacet: already routed");
        require(
            IDiamondLoupe(diamond).facetAddress(MinerRegistryFacet.getMiner.selector) != address(0),
            "AddMinerRequalifyFacet: no MinerRegistryFacet"
        );
        uint256 id = vm.envOr("LAYOUT_CHECK_ID", MinerRegistryFacet(diamond).minerCount());
        checkLayout(diamond, id);
        console.log("layout ok at registration", id);

        uint256 pk = vm.envOr("PRIVATE_KEY", uint256(0));
        if (pk != 0) vm.startBroadcast(pk);
        else vm.startBroadcast(); // --unlocked --sender <owner> (fork rehearsal)
        facet = address(new MinerRequalifyFacet());
        bytes4[] memory sels = new bytes4[](1);
        sels[0] = sel;
        IDiamondCut.FacetCut[] memory cut = new IDiamondCut.FacetCut[](1);
        cut[0] = IDiamondCut.FacetCut(facet, IDiamondCut.FacetCutAction.Add, sels);
        IDiamondCut(diamond).diamondCut(cut, address(0), "");
        vm.stopBroadcast();

        require(IDiamondLoupe(diamond).facetAddress(sel) == facet, "AddMinerRequalifyFacet: not routed");
        console.log("MinerRequalifyFacet:", facet);
    }

    /// Reverts unless this code's minerRecords slots hold what the live getMiner returns for `id`.
    function checkLayout(address diamond, uint256 id) public view {
        (address owner,,, bool active,,,, string[] memory intents) = MinerRegistryFacet(diamond).getMiner(id);
        require(owner != address(0) && intents.length > 0, "AddMinerRequalifyFacet: no record to check");
        DiamondStorage.MinerRecord storage r = DiamondStorage.getStorage().minerRecords[id];
        string[] storage list = r.supportedIntents;
        uint256 base;
        uint256 listSlot;
        assembly {
            base := r.slot
            listSlot := list.slot
        }
        uint256 w = uint256(vm.load(diamond, bytes32(base)));
        require(
            w & type(uint160).max == uint256(uint160(owner)) && ((w >> 160) & 0xff != 0) == active,
            "AddMinerRequalifyFacet: miner/active slot mismatch"
        );
        require(
            uint256(vm.load(diamond, bytes32(listSlot))) == intents.length,
            "AddMinerRequalifyFacet: supportedIntents slot mismatch"
        );
    }
}
