// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Script.sol";
import "forge-std/console.sol";
import "../evm/interfaces/diamond/IDiamondCut.sol";
import "../evm/facets/AdminFacet.sol";
import "./SafeTx.sol";
import "./UpgradeGuard.sol";

/**
 * @title UpgradeFacet
 * @notice Example script showing how to upgrade a facet in Diamond
 * @dev This demonstrates the upgrade process using diamondCut. With SAFE=<the
 *      owner Safe> it sends nothing and writes the cut as a Safe Transaction
 *      Builder file (SAFE_TX_FILE, default safe-upgrade/facet.json) instead.
 */
contract UpgradeFacet is SafeTx, UpgradeGuard {
    function run() external {
        // Get Diamond address from environment
        address diamondAddress = vm.envAddress("DIAMOND_ADDRESS");
        require(diamondAddress != address(0), "DIAMOND_ADDRESS must be set");
        // The same refusals as UpgradeDiamond: one facet can misread old storage too.
        refuseUnsafe(diamondAddress);

        address safe = vm.envOr("SAFE", address(0));
        if (safe == address(0)) vm.startBroadcast(vm.envUint("PRIVATE_KEY"));

        // Get facet address to upgrade to
        address newFacetAddress = vm.envAddress("NEW_FACET_ADDRESS");
        require(newFacetAddress != address(0), "NEW_FACET_ADDRESS must be set");

        // Get function selectors to replace (comma-separated hex strings)
        // Example: "0x12345678,0x87654321"
        string memory selectorsStr = vm.envString("FUNCTION_SELECTORS");
        
        console.log("=== Upgrading Facet ===");
        console.log("Diamond address:", diamondAddress);
        console.log("New facet address:", newFacetAddress);
        console.log("Function selectors:", selectorsStr);

        // Parse function selectors
        bytes4[] memory selectors = parseSelectors(selectorsStr);

        // Create FacetCut array
        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](1);
        cuts[0] = IDiamondCut.FacetCut({
            facetAddress: newFacetAddress,
            action: IDiamondCut.FacetCutAction.Replace,
            functionSelectors: selectors
        });

        // Call diamondCut through Diamond
        bytes memory diamondCutData = abi.encodeWithSelector(
            IDiamondCut.diamondCut.selector,
            cuts,
            address(0),
            new bytes(0)
        );
        if (safe != address(0)) {
            _writeSafeCut(diamondAddress, safe, vm.envOr("SAFE_TX_FILE", string("safe-upgrade/facet.json")), diamondCutData);
            return;
        }

        (bool success, bytes memory returnData) = diamondAddress.call(diamondCutData);
        if (!success) {
            if (returnData.length > 0) {
                assembly {
                    let returndata_size := mload(returnData)
                    revert(add(32, returnData), returndata_size)
                }
            } else {
                revert("Facet upgrade failed");
            }
        }

        console.log("Facet upgraded successfully!");

        vm.stopBroadcast();
    }

    /// Comma-separated 4-byte selectors ("0x12345678, 0x87654321"); spaces are trimmed.
    function parseSelectors(string memory selectorsStr) public pure returns (bytes4[] memory) {
        string[] memory parts = splitString(selectorsStr, ",");
        bytes4[] memory selectors = new bytes4[](parts.length);
        for (uint256 i = 0; i < parts.length; i++) {
            bytes memory b = vm.parseBytes(vm.trim(parts[i]));
            require(b.length == 4, string.concat("UpgradeFacet: not a 4-byte selector: ", parts[i]));
            selectors[i] = bytes4(b);
        }
        return selectors;
    }

    /// Writes the cut as a Safe Transaction Builder file at `file` (its directory
    /// is created), once `safe` is checked to own the diamond.
    function _writeSafeCut(address diamond, address safe, string memory file, bytes memory cutData) internal {
        require(AdminFacet(diamond).owner() == safe, "UpgradeFacet: SAFE is not the diamond's owner");
        bytes[] memory calls = new bytes[](1);
        calls[0] = cutData;
        vm.createDir(_dirOf(file), true);
        _safeFile(file, safe, diamond, calls);
    }

    /// The directory part of `path` ("." when it has none).
    function _dirOf(string memory path) internal pure returns (string memory) {
        bytes memory p = bytes(path);
        for (uint256 i = p.length; i > 0; i--) {
            if (p[i - 1] == "/") {
                bytes memory d = new bytes(i - 1);
                for (uint256 j = 0; j < i - 1; j++) d[j] = p[j];
                return string(d);
            }
        }
        return ".";
    }

    function splitString(string memory str, string memory delimiter) internal pure returns (string[] memory) {
        return vm.split(str, delimiter);
    }
}

