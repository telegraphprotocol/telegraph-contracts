// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Script.sol";
import "forge-std/console.sol";
import "../evm/interfaces/diamond/IDiamondCut.sol";
import "../evm/interfaces/diamond/IDiamondLoupe.sol";
import "../evm/facets/EscrowBondFacet.sol";
import "./FacetSelectors.sol";
import "./UpgradeGuard.sol";

/// @title AddEscrowBondFacet
/// @notice Owner only: deploys EscrowBondFacet and routes its selectors with
/// one Add cut. No existing facet or selector changes. With BOND_ATTESTER set
/// it also sets the attester (the node key), which turns the feature on.
///
///   DIAMOND_ADDRESS=0x… PRIVATE_KEY=<owner> [BOND_ATTESTER=0x…] \
///   forge script script/AddEscrowBondFacet.s.sol --rpc-url $RPC --broadcast \
///     --skip-simulation --gas-estimate-multiplier 110
contract AddEscrowBondFacet is Script, UpgradeGuard {
    function run() external returns (address facet) {
        address diamond = vm.envAddress("DIAMOND_ADDRESS");
        address attester = vm.envOr("BOND_ATTESTER", address(0));
        refuseUnsafe(diamond);
        bytes4[] memory sels = FacetSelectors.getEscrowBondSelectors();
        for (uint256 i = 0; i < sels.length; i++) {
            require(IDiamondLoupe(diamond).facetAddress(sels[i]) == address(0), "AddEscrowBondFacet: already routed");
        }

        uint256 pk = vm.envOr("PRIVATE_KEY", uint256(0));
        if (pk != 0) vm.startBroadcast(pk);
        else vm.startBroadcast(); // --unlocked --sender <owner> (fork rehearsal)
        facet = address(new EscrowBondFacet());
        IDiamondCut.FacetCut[] memory cut = new IDiamondCut.FacetCut[](1);
        cut[0] = IDiamondCut.FacetCut(facet, IDiamondCut.FacetCutAction.Add, sels);
        IDiamondCut(diamond).diamondCut(cut, address(0), "");
        if (attester != address(0)) EscrowBondFacet(diamond).setBondAttester(attester);
        vm.stopBroadcast();

        console.log("EscrowBondFacet:", facet);
        (address a, bool on) = EscrowBondFacet(diamond).bondFromEscrowConfig();
        console.log("attester:", a);
        console.log("enabled:", on);
    }
}
