// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./LibDiamond.sol";
import "../interfaces/diamond/IDiamondCut.sol";

/// @title LibDiamondCutOps
/// @notice The cut itself for AdminFacet.diamondCut: LibDiamond.diamondCut,
/// moved out of the facet so it deploys in one transaction under EIP-7825. A
/// linked library run through delegatecall, so it edits the diamond's selector
/// table exactly as the facet's own code did. It does no authorization: the
/// facet checks the owner before it calls in, and Solidity
/// refuses a direct call to a state-changing library function, so it cannot be
/// reached any other way.
library LibDiamondCutOps {
    function cut(IDiamondCut.FacetCut[] calldata _diamondCut, address _init, bytes calldata _calldata) external {
        LibDiamond.diamondCut(_diamondCut, _init, _calldata);
    }
}
