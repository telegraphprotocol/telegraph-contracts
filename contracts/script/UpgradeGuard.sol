// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import "forge-std/Script.sol";
import "../evm/interfaces/diamond/IDiamondLoupe.sol";
import "../evm/facets/AdminFacet.sol";
import "../evm/facets/JobFacet.sol";
import "../evm/facets/LedgerFacet.sol";
import "../evm/facets/WebSocketFacet.sol";

/// The checks UpgradeDiamond and UpgradeFacet run before cutting anything:
/// these facets must not go into a diamond whose storage they would misread.
abstract contract UpgradeGuard is Script {
    /// recordDelivery(address,uint256,bytes32): #320 removed it from WebSocketFacet.
    bytes4 internal constant RECORD_DELIVERY = 0xc5a61958;

    /// Reverts unless these facets can be cut into `diamond` without misreading
    /// its storage. upgrade() runs it first, in a dry run too.
    function refuseUnsafe(address diamond) public view {
        IDiamondLoupe loupe = IDiamondLoupe(diamond);
        // These facets check one ERC-173 owner: never cut them into an older AuthLib diamond.
        require(
            loupe.facetAddress(AdminFacet.pendingOwner.selector) != address(0),
            "UpgradeDiamond: an AuthLib diamond; never cut these facets into it"
        );
        // The ledger (LibLedger) replaced escrow on fresh diamonds only: one
        // that routes the old EscrowFacet may hold escrow the ledger cannot see.
        require(
            loupe.facetAddress(bytes4(keccak256("totalEscrowed()"))) == address(0)
                && loupe.facetAddress(LedgerFacet.activeLedgerRoot.selector) != address(0),
            "UpgradeDiamond: not a ledger diamond (old escrow); redeploy fresh"
        );
        // Job records moved to LibJobRing: swapping JobFacet on a diamond whose
        // jobs are in the old layout (beta 2) would strand every funded job's USDC.
        require(
            loupe.facetAddress(JobFacet.jobRingSize.selector) != address(0) || JobFacet(diamond).jobCount() == 0,
            "UpgradeDiamond: jobs exist in the old record layout; redeploy fresh"
        );
        // #320 repacked MinerRecord and the job status bits and added no selector;
        // a ledger diamond from before it still runs a WebSocketFacet with recordDelivery.
        address ws = loupe.facetAddress(WebSocketFacet.isBlacklisted.selector);
        require(
            ws != address(0) && !_codeHas(ws, RECORD_DELIVERY),
            "UpgradeDiamond: a ledger diamond from before #320 (old storage layout); redeploy fresh"
        );
    }

    /// Whether `a`'s code pushes `sel` (PUSH4 sel): its dispatcher has that function.
    function _codeHas(address a, bytes4 sel) internal view returns (bool) {
        bytes memory c = a.code;
        for (uint256 i = 0; i + 5 <= c.length; i++) {
            bytes32 w;
            assembly ("memory-safe") {
                w := mload(add(add(c, 33), i))
            }
            if (c[i] == 0x63 && bytes4(w) == sel) return true;
        }
        return false;
    }
}
