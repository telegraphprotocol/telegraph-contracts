// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import "forge-std/Script.sol";
import "forge-std/console.sol";
import "../evm/facets/MinerRegistryFacet.sol";

/**
 * @title RegisterBogusMiners
 * @notice Throwaway registration probe: registers N miners declaring a random
 *         5-10 intents each, reads the records back, then deregisters them.
 *
 * The point is the subset check in LibMinerRegistryOps._register — every
 * declared intent must be in the canonical set or the whole call reverts with
 * "unsupported intent". Registering against random draws from the live
 * canonical list is therefore an end-to-end assertion that the intents really
 * are canonical and usable by a miner, not just that a counter went up.
 *
 * It deregisters what it registered in the same run because these records are
 * visible to every node watching the diamond: the YAML URLs are fake, so a
 * node that hydrates them logs fetch failures until someone cleans up.
 * Deregistration flips active=false, which is what the node filters on.
 * Set KEEP=1 to leave them registered.
 *
 * Env:
 *   DIAMOND_ADDRESS  target diamond
 *   PRIVATE_KEY      any funded key (registerMiner is permissionless)
 *   MINERS           how many to register (default 4)
 *   SEED             randomness seed (default 1)
 *   KEEP             1 to skip deregistration (default 0)
 */
contract RegisterBogusMiners is Script {
    function run() external {
        address diamond = vm.envAddress("DIAMOND_ADDRESS");
        uint256 privateKey = vm.envUint("PRIVATE_KEY");
        uint256 minerCount = vm.envOr("MINERS", uint256(4));
        uint256 seed = vm.envOr("SEED", uint256(1));
        bool keep = vm.envOr("KEEP", uint256(0)) == 1;

        MinerRegistryFacet registry = MinerRegistryFacet(diamond);
        address me = vm.addr(privateKey);

        string[] memory canonical = registry.getCanonicalIntents();
        console.log("Canonical intents on chain:", canonical.length);
        require(canonical.length > 10, "not enough canonical intents to sample");

        uint256[] memory ids = new uint256[](minerCount);

        for (uint256 m = 0; m < minerCount; m++) {
            // 5-10 distinct intents, drawn by rejection sampling on the seed.
            uint256 rnd = uint256(keccak256(abi.encodePacked(seed, m, "count")));
            uint256 k = 5 + (rnd % 6);

            string[] memory picked = new string[](k);
            uint256[] memory pickedIdx = new uint256[](k);
            uint256 got = 0;
            uint256 nonce = 0;
            while (got < k) {
                uint256 idx = uint256(keccak256(abi.encodePacked(seed, m, nonce))) % canonical.length;
                nonce++;
                bool dup = false;
                for (uint256 j = 0; j < got; j++) {
                    if (pickedIdx[j] == idx) { dup = true; break; }
                }
                if (dup) continue;
                pickedIdx[got] = idx;
                picked[got] = canonical[idx];
                got++;
            }

            console.log("");
            console.log("miner", m, "declaring intents:", k);
            for (uint256 j = 0; j < k; j++) {
                console.log("   -", picked[j]);
            }

            string memory yamlUrl = string.concat("https://example.invalid/bogus-miner-", vm.toString(m), ".yaml");
            bytes32 yamlHash = keccak256(abi.encodePacked("bogus", seed, m, block.timestamp));

            vm.startBroadcast(privateKey);
            ids[m] = registry.registerMiner(yamlUrl, yamlHash, me, 10_000, picked);
            vm.stopBroadcast();

            console.log("   registered id:", ids[m]);
        }

        // Read back: the record must carry exactly what was declared.
        for (uint256 m = 0; m < minerCount; m++) {
            (address miner,,, bool active,,,, string[] memory supported) = registry.getMiner(ids[m]);
            console.log("readback id", ids[m]);
            console.log("   miner ", miner);
            console.log("   active", active);
            console.log("   intents", supported.length);
            require(miner == me, "readback: wrong miner");
            require(active, "readback: not active");
            require(supported.length >= 5 && supported.length <= 10, "readback: wrong intent count");
            for (uint256 j = 0; j < supported.length; j++) {
                require(registry.isCanonicalIntent(supported[j]), "readback: non-canonical intent stored");
            }
        }

        if (keep) {
            console.log("KEEP=1, leaving the probe miners registered.");
            return;
        }

        for (uint256 m = 0; m < minerCount; m++) {
            vm.startBroadcast(privateKey);
            registry.deregisterMiner(ids[m]);
            vm.stopBroadcast();
            (,,, bool active,,,,) = registry.getMiner(ids[m]);
            require(!active, "deregister: still active");
            console.log("deregistered id:", ids[m]);
        }
    }
}
