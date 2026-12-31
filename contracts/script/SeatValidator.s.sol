// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Script.sol";
import "forge-std/console.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "../evm/facets/ValidatorRegistryFacet.sol";
import "../evm/facets/ViewFacet.sol";

/// @title SeatValidator
/// @notice Registers the validator DeployProd approved (approveValidatorSeat),
/// sent by its manager key, with the operator's BLS public key and proof of
/// possession over keccak256(manager) (`go run ./cmd/blspop -manager <manager>`).
/// An operator other than the manager must first send
/// approveOperatorManager(manager) itself.
/// Stakes VALIDATOR_STAKE (default: the minimum, one whole stake token).
///
///   DIAMOND_ADDRESS, MANAGER_KEY (or --ledger with SENDER), OPERATOR_ADDRESS,
///   BLS_PUBKEY, BLS_POP, VALIDATOR_STAKE (optional)
contract SeatValidator is Script {
    function run() external {
        address d = vm.envAddress("DIAMOND_ADDRESS");
        ValidatorRegistryFacet v = ValidatorRegistryFacet(d);
        uint256 stake = vm.envOr("VALIDATOR_STAKE", v.validatorMinStake());
        address token = ViewFacet(d).machinaToken();
        uint256 pk = vm.envOr("MANAGER_KEY", uint256(0));
        if (pk != 0) vm.startBroadcast(pk);
        else vm.startBroadcast(vm.envAddress("SENDER"));
        IERC20(token).approve(d, stake);
        v.registerValidatorProfile(
            vm.envAddress("OPERATOR_ADDRESS"), vm.envBytes("BLS_PUBKEY"), vm.envBytes("BLS_POP"), stake
        );
        vm.stopBroadcast();
        address operator = vm.envAddress("OPERATOR_ADDRESS");
        require(v.isActiveValidator(operator), "SeatValidator: operator not active");
        console.log("Validator seated; operator:", operator);
        console.log("Stake:", stake);
    }
}
