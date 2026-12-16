// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import "forge-std/Script.sol";
import "forge-std/console.sol";
import "../evm/facets/MinerRegistryFacet.sol";
import "../evm/facets/IntentCatalogFacet.sol";
import "../evm/libraries/GenesisIntents.sol";
import "../evm/libraries/LibIntentCatalog.sol";

/**
 * @title RegisterIntentCatalog
 * @notice Brings a deployed diamond's intent catalog (LibIntentCatalog) up to
 *         date, as its admin:
 *
 *   1. Adds every genesis prefix (GenesisIntents.list + kinds) the chain does
 *      not have yet. Refuses while any genesis name has no kind. Re-running is
 *      a no-op.
 *   2. If INTENTS_FILE is set, adds (or edits: addIntent upserts) the intents
 *      it lists, with their descriptions and specs. Each must extend a
 *      registered prefix.
 *
 * Replaces UpdateIntentDescriptions.s.sol and AddMandatoryIntents.s.sol, which
 * pushed the genesis names as INTENTS; they are prefixes now.
 *
 * Specs are read from JSON field by field, not with abi.decode: forge decodes
 * a JSON object into a struct by sorted key order, which the Spec struct does
 * not follow. A forge script also avoids `cast send`'s argument parser, which
 * breaks on the escaped quotes descriptions carry.
 *
 * INTENTS_FILE format:
 *   { "intents": [ {
 *       "intent": "FX_NOW_EUR",
 *       "description": "...",
 *       "spec": {                       // omit for a judgment intent
 *         "comparatorCode": 2, "toleranceBps": 50, "scale": 10000,
 *         "questionKeys": ["EUR"],
 *         "questionTemplate": "What is the current USD/{key} mid-market exchange rate?",
 *         "label": "FX_NOW_EUR mid-market rate",
 *         "fusion": "", "responseFormat": "", "truthParams": "{}"
 *       } } ] }
 *
 * Env:
 *   DIAMOND_ADDRESS  target diamond
 *   PRIVATE_KEY      the diamond owner's key
 *   CHUNK_SIZE       prefixes per transaction (default 12)
 *   INTENTS_FILE     optional path to the intents JSON above
 *   DRY_RUN          1: print what would be sent, send nothing
 */
contract RegisterIntentCatalog is Script {
    function run() external {
        MinerRegistryFacet registry = MinerRegistryFacet(vm.envAddress("DIAMOND_ADDRESS"));
        uint256 privateKey = vm.envUint("PRIVATE_KEY");
        bool dryRun = vm.envOr("DRY_RUN", uint256(0)) == 1;

        _addMissingPrefixes(registry, privateKey, dryRun);

        string memory file = vm.envOr("INTENTS_FILE", string(""));
        if (bytes(file).length > 0) _addIntents(registry, privateKey, dryRun, vm.readFile(file));
    }

    function _addMissingPrefixes(MinerRegistryFacet registry, uint256 privateKey, bool dryRun) internal {
        string memory missingKind = GenesisIntents.missingKind();
        require(
            bytes(missingKind).length == 0,
            string.concat("GenesisIntents: no kind for genesis prefix ", missingKind, " - set it in kinds()")
        );
        string[] memory names = GenesisIntents.list();
        uint8[] memory kinds = GenesisIntents.kinds();
        uint256 chunkSize = vm.envOr("CHUNK_SIZE", uint256(12));
        require(chunkSize > 0, "CHUNK_SIZE must be > 0");

        uint256 missing;
        bool[] memory needed = new bool[](names.length);
        for (uint256 i = 0; i < names.length; i++) {
            if (registry.prefixKind(names[i]) == 0) {
                needed[i] = true;
                missing++;
            }
        }
        console.log("Genesis prefixes missing on chain:", missing);
        if (missing == 0 || dryRun) return;

        string[] memory addNames = new string[](missing);
        uint8[] memory addKinds = new uint8[](missing);
        uint256 n;
        for (uint256 i = 0; i < names.length; i++) {
            if (!needed[i]) continue;
            (addNames[n], addKinds[n]) = (names[i], kinds[i]);
            n++;
        }
        for (uint256 start = 0; start < missing; start += chunkSize) {
            uint256 end = start + chunkSize > missing ? missing : start + chunkSize;
            string[] memory chunkNames = new string[](end - start);
            uint8[] memory chunkKinds = new uint8[](end - start);
            for (uint256 i = start; i < end; i++) {
                (chunkNames[i - start], chunkKinds[i - start]) = (addNames[i], addKinds[i]);
            }
            vm.startBroadcast(privateKey);
            registry.addPrefixes(chunkNames, chunkKinds);
            vm.stopBroadcast();
        }
    }

    function _addIntents(MinerRegistryFacet registry, uint256 privateKey, bool dryRun, string memory json) internal {
        (string[] memory intents, string[] memory descriptions, LibIntentCatalog.Spec[] memory specs) =
            parseIntents(json);
        for (uint256 i = 0; i < intents.length; i++) {
            console.log("  intent:", intents[i]);
            if (dryRun) continue;
            vm.startBroadcast(privateKey);
            IntentCatalogFacet(address(registry)).addIntent(intents[i], descriptions[i], specs[i]);
            vm.stopBroadcast();
        }
    }

    /// @notice Reads an INTENTS_FILE document (format in the contract doc).
    /// Public so a test can check a checked-in file against the contract's
    /// rules (tests/IntentCatalogFiles.t.sol).
    function parseIntents(string memory json)
        public
        view
        returns (string[] memory intents, string[] memory descriptions, LibIntentCatalog.Spec[] memory specs)
    {
        uint256 n;
        while (vm.keyExistsJson(json, string.concat(".intents[", vm.toString(n), "]"))) n++;
        intents = new string[](n);
        descriptions = new string[](n);
        specs = new LibIntentCatalog.Spec[](n);
        for (uint256 i = 0; i < n; i++) {
            string memory at = string.concat(".intents[", vm.toString(i), "]");
            intents[i] = vm.parseJsonString(json, string.concat(at, ".intent"));
            descriptions[i] = vm.parseJsonString(json, string.concat(at, ".description"));
            specs[i] = _spec(json, string.concat(at, ".spec"));
        }
    }

    /// An absent spec (a judgment intent) is the empty Spec.
    function _spec(string memory json, string memory at) internal view returns (LibIntentCatalog.Spec memory s) {
        if (!vm.keyExistsJson(json, at)) return s;
        s.comparatorCode = uint8(vm.parseJsonUint(json, string.concat(at, ".comparatorCode")));
        s.toleranceBps = uint32(vm.parseJsonUint(json, string.concat(at, ".toleranceBps")));
        s.scale = uint64(vm.parseJsonUint(json, string.concat(at, ".scale")));
        s.questionKeys = vm.parseJsonStringArray(json, string.concat(at, ".questionKeys"));
        s.questionTemplate = vm.parseJsonString(json, string.concat(at, ".questionTemplate"));
        s.label = _optString(json, string.concat(at, ".label"));
        s.fusion = _optString(json, string.concat(at, ".fusion"));
        s.responseFormat = _optString(json, string.concat(at, ".responseFormat"));
        s.truthParams = _optString(json, string.concat(at, ".truthParams"));
    }

    function _optString(string memory json, string memory key) internal view returns (string memory) {
        return vm.keyExistsJson(json, key) ? vm.parseJsonString(json, key) : "";
    }
}
