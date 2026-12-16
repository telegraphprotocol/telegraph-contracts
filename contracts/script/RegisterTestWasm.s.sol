// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;
import "forge-std/Script.sol";
import "forge-std/console.sol";
import "../evm/facets/IntentRegistryFacet.sol";

/// @notice Registers a WASM scoring module on-chain, bound to one prefix.
///
/// The MACHINA mint/approve this script used to do has been removed: registerWasm
/// has taken no bond since audit 2026-08-03 (MF-09) disabled it, so minting and
/// approving 10,000 MACHINA was preparing for a transfer that never happens.
///
/// WASM_INTENT must be a registered PREFIX (see MinerRegistryFacet.addPrefix,
/// LibIntentCatalog), e.g. FX_NOW, not an intent such as FX_NOW_EUR: a module
/// serves a family, and registerWasm reverts on anything else.
contract RegisterTestWasm is Script {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address diamond = vm.envAddress("DIAMOND_ADDRESS");
        string memory wasmUrl = vm.envString("WASM_URL");
        bytes32 wasmHash = vm.envBytes32("WASM_HASH");
        string memory intent = vm.envString("WASM_INTENT");
        // The author's Machina payout address. Defaults to the broadcasting key
        // when unset, which is fine for a throwaway test registration and is
        // exactly what the facet refuses to assume for a real one.
        address feeAddress = vm.envOr("WASM_FEE_ADDRESS", vm.addr(pk));
        // Hosted, runnable execution endpoint (plumbing only, see WasmRecord).
        // Required by the facet just like wasmUrl, so no default here either.
        string memory wasmRunnableUrl = vm.envString("WASM_RUNNABLE_URL");

        vm.startBroadcast(pk);

        uint256 registrationId =
            IntentRegistryFacet(diamond).registerWasm(wasmHash, wasmUrl, intent, feeAddress, wasmRunnableUrl);

        console.log("WASM registered, registrationId:", registrationId);
        console.log("bound to intent:", intent);
        console.log("payout address:", feeAddress);

        vm.stopBroadcast();
    }
}
