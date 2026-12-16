// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import "forge-std/Script.sol";
import "forge-std/console.sol";
import "../evm/facets/MinerRegistryFacet.sol";
import "../evm/facets/IntentCatalogFacet.sol";
import "../evm/libraries/LibIntentCatalog.sol";

/**
 * @title ApplyIntentKinds
 * @notice Sets each listed intent's own kind from KINDS_FILE with
 *         setIntentKinds (CHUNK per call, default 25), then adds each listed
 *         spec. Needs setIntentKinds on the diamond (UpgradeDiamond on a live one).
 *
 * setIntentKinds clears a changed intent's spec, so the specs are added after
 * all kinds are set. Each intent keeps its on-chain description unless its
 * entry gives a "description". An intent
 * already at its kind is skipped on a rerun; the specs are sent again (an
 * upsert). DRY_RUN only lists the changes: a fork run is what tests them.
 *
 * KINDS_FILE: contracts/script/intents/kinds-2026-11.json
 *   { "kinds": [ { "intent": "GAS_PRICE_GENERAL", "kind": 1 } ],
 *     "intents": [ { "intent": "GAS_PRICE_GENERAL", "description": "optional", "spec": { ...as INTENTS_FILE... } } ] }
 *
 * Usage:
 *   DRY_RUN=true KINDS_FILE=... DIAMOND_ADDRESS=0x... \
 *     forge script script/ApplyIntentKinds.s.sol --fork-url "$RPC"
 *   PRIVATE_KEY=0x... KINDS_FILE=... DIAMOND_ADDRESS=0x... \
 *     forge script script/ApplyIntentKinds.s.sol --rpc-url "$RPC" --broadcast --slow \
 *     --skip-simulation --gas-estimate-multiplier 110
 * SENDER=0x... instead of PRIVATE_KEY: an unlocked account (an anvil fork with --unlocked).
 */
contract ApplyIntentKinds is Script {
    function run() external {
        address diamond = vm.envAddress("DIAMOND_ADDRESS");
        bool dry = vm.envOr("DRY_RUN", false);
        uint256 pk = dry ? 0 : vm.envOr("PRIVATE_KEY", uint256(0));
        address sender = pk != 0 ? vm.addr(pk) : vm.envOr("SENDER", address(0));
        uint256 chunk = vm.envOr("CHUNK", uint256(25));
        string memory json = vm.readFile(vm.envString("KINDS_FILE"));
        MinerRegistryFacet registry = MinerRegistryFacet(diamond);

        (string[] memory todo, uint8[] memory kinds) = _pending(json, registry);
        for (uint256 i = 0; i < todo.length; i++) {
            console.log(string.concat("setIntentKinds ", todo[i], " -> ", vm.toString(uint256(kinds[i]))));
        }
        for (uint256 start = 0; !dry && start < todo.length; start += chunk) {
            uint256 n = todo.length - start < chunk ? todo.length - start : chunk;
            string[] memory ci = new string[](n);
            uint8[] memory ck = new uint8[](n);
            for (uint256 j = 0; j < n; j++) {
                (ci[j], ck[j]) = (todo[start + j], kinds[start + j]);
            }
            _start(pk, sender);
            registry.setIntentKinds(ci, ck);
            vm.stopBroadcast();
        }

        uint256 specs;
        for (uint256 i = 0; vm.keyExistsJson(json, string.concat(".intents[", vm.toString(i), "]")); i++) {
            string memory at = string.concat(".intents[", vm.toString(i), "]");
            string memory intent = vm.parseJsonString(json, string.concat(at, ".intent"));
            string memory description = registry.getIntentDescription(intent);
            require(bytes(description).length > 0, string.concat("not on chain: ", intent));
            string memory newDescription = _opt(json, string.concat(at, ".description"));
            if (bytes(newDescription).length > 0) description = newDescription;
            LibIntentCatalog.Spec memory spec = _spec(json, string.concat(at, ".spec"));
            console.log(string.concat("addIntent ", intent));
            specs++;
            if (dry) continue;
            _start(pk, sender);
            IntentCatalogFacet(diamond).addIntent(intent, description, spec);
            vm.stopBroadcast();
        }
        console.log("kinds changed:", todo.length);
        console.log("specs added:", specs);
    }

    /// The listed intents not yet at their kind.
    function _pending(string memory json, MinerRegistryFacet registry)
        internal
        view
        returns (string[] memory todo, uint8[] memory kinds)
    {
        uint256 n;
        while (vm.keyExistsJson(json, string.concat(".kinds[", vm.toString(n), "]"))) n++;
        todo = new string[](n);
        kinds = new uint8[](n);
        uint256 m;
        for (uint256 i = 0; i < n; i++) {
            string memory at = string.concat(".kinds[", vm.toString(i), "]");
            string memory intent = vm.parseJsonString(json, string.concat(at, ".intent"));
            uint8 kind = uint8(vm.parseJsonUint(json, string.concat(at, ".kind")));
            uint8 old = registry.intentKind(intent);
            require(old != 0, string.concat("not an intent: ", intent));
            if (old == kind) continue;
            (todo[m], kinds[m]) = (intent, kind);
            m++;
        }
        assembly {
            mstore(todo, m)
            mstore(kinds, m)
        }
    }

    function _start(uint256 pk, address sender) internal {
        if (pk != 0) vm.startBroadcast(pk);
        else vm.startBroadcast(sender);
    }

    // As RegisterIntentCatalog._spec: field by field, since forge decodes JSON objects in key order.
    function _spec(string memory json, string memory at) internal view returns (LibIntentCatalog.Spec memory s) {
        s.comparatorCode = uint8(vm.parseJsonUint(json, string.concat(at, ".comparatorCode")));
        s.toleranceBps = uint32(vm.parseJsonUint(json, string.concat(at, ".toleranceBps")));
        s.scale = uint64(vm.parseJsonUint(json, string.concat(at, ".scale")));
        s.questionKeys = vm.parseJsonStringArray(json, string.concat(at, ".questionKeys"));
        s.questionTemplate = vm.parseJsonString(json, string.concat(at, ".questionTemplate"));
        s.label = _opt(json, string.concat(at, ".label"));
        s.fusion = _opt(json, string.concat(at, ".fusion"));
        s.responseFormat = _opt(json, string.concat(at, ".responseFormat"));
        s.truthParams = _opt(json, string.concat(at, ".truthParams"));
    }

    function _opt(string memory json, string memory key) internal view returns (string memory) {
        return vm.keyExistsJson(json, key) ? vm.parseJsonString(json, key) : "";
    }
}
