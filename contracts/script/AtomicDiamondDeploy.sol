// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../evm/facets/core/Diamond.sol";
import "../evm/interfaces/diamond/IDiamondCut.sol";

/// Creates the diamond and initializes it in one transaction.
///
/// The owner (ERC-173) is set by the Diamond constructor. AdminFacet.initializeDiamond
/// may be called by anyone until it has run once; it grants no authority, but
/// deployed in two transactions someone else could set the chain and token
/// metadata first. Here there is no such block.
contract AtomicDiamondDeploy {
    address public immutable diamond;

    constructor(IDiamondCut.FacetCut[] memory cuts, address owner, bytes memory initData) {
        Diamond d = new Diamond(cuts, Diamond.DiamondArgs({owner: owner}));
        (bool ok, bytes memory ret) = address(d).call(initData);
        if (!ok) {
            assembly {
                revert(add(ret, 32), mload(ret))
            }
        }
        diamond = address(d);
    }
}
