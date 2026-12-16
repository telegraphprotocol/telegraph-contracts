// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;
import "forge-std/Script.sol";
import "forge-std/console.sol";

contract ConfigureDiamond is Script {
    function run() external {
        // It makes the deployer the Treasury and turns BLS off (Talha 11-04).
        require(block.chainid == 31337, "ConfigureDiamond: local chain (31337) only");
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address diamond = vm.envAddress("DIAMOND_ADDRESS");
        address deployer = vm.addr(pk);

        // Known addresses on Base Sepolia
        address usdc = 0xfFC3a7e0F71E9b48D8DBa86dc7d7B44aB24edD18;

        vm.startBroadcast(pk);

        // Set USDC token
        (bool ok,) = diamond.call(abi.encodeWithSignature("setUSDCToken(address)", usdc)); require(ok);
        console.log("USDC token set");

        // Treasury = deployer
        (ok,) = diamond.call(abi.encodeWithSignature("setTreasury(address)", deployer)); require(ok);
        console.log("Treasury:", deployer);

        // BLS verification bypassed on both epoch and job paths (dev mode)
        (ok,) = diamond.call(abi.encodeWithSignature("setBLSBypass(bool,bool)", true, true)); require(ok);
        console.log("BLS verification bypassed (dev mode)");

        // Optional: the watcher's key may halt the ledger (guardianHalt)
        address guardian = vm.envOr("LEDGER_GUARDIAN", address(0));
        if (guardian != address(0)) {
            (ok,) = diamond.call(abi.encodeWithSignature("setLedgerGuardian(address)", guardian)); require(ok);
            console.log("Ledger guardian:", guardian);
        }

        // Job base price = 10000 μUSDC = $0.01
        (ok,) = diamond.call(abi.encodeWithSignature("setJobBasePrice(uint256)", 10000)); require(ok);
        console.log("Job base price: 10000 uUSDC");

        console.log("Config complete!");
        vm.stopBroadcast();
    }
}
