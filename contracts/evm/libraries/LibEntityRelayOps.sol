// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./LibMetaTx.sol";
import "./LibEntityRegistryOps.sol";
import "./LibMinerRelayOps.sol";

/// @title LibEntityRelayOps
/// @notice IntentRegistryFacet's relayed entry points (registerWasmFor,
/// deregisterEntityFor): verify the principal's EIP-712 signature, consume its
/// nonce, then run the same path as a direct call (LibEntityRegistryOps). The
/// signature establishes who is asking, never what they may do. A linked
/// library run through delegatecall on the diamond's storage; separate only so
/// every piece deploys in one transaction under EIP-7825.
library LibEntityRelayOps {
    bytes32 private constant REGISTER_WASM_TYPEHASH = keccak256(
        "RegisterWasm(address author,bytes32 wasmHash,string wasmUrl,string intent,address feeAddress,string wasmRunnableUrl,uint256 maxBond,uint256 nonce,uint256 deadline)"
    );
    bytes32 private constant DEREGISTER_ENTITY_TYPEHASH = keccak256(
        "DeregisterEntity(address principal,uint256 registrationId,uint8 entityType,uint256 nonce,uint256 deadline)"
    );

    function registerWasmFor(
        address author,
        bytes32 wasmHash,
        string calldata wasmUrl,
        string calldata intent,
        address feeAddress,
        string calldata wasmRunnableUrl,
        uint256 maxBond,
        uint256 deadline,
        bytes calldata signature
    ) external returns (uint256 registrationId) {
        LibMetaTx.authorize(
            author,
            keccak256(
                abi.encode(
                    REGISTER_WASM_TYPEHASH,
                    author,
                    wasmHash,
                    keccak256(bytes(wasmUrl)),
                    keccak256(bytes(intent)),
                    feeAddress,
                    keccak256(bytes(wasmRunnableUrl)),
                    maxBond,
                    LibMetaTx.nonceOf(author),
                    deadline
                )
            ),
            deadline,
            signature
        );
        uint256 before = LibMinerRelayOps.bondTokenOf(author);
        registrationId = LibEntityRegistryOps.registerWasm(author, wasmHash, wasmUrl, intent, feeAddress, wasmRunnableUrl);
        LibMinerRelayOps.requireBondWithin(author, before, maxBond);
    }

    function deregisterEntityFor(
        address principal,
        uint256 registrationId,
        uint8 entityType,
        uint256 deadline,
        bytes calldata signature
    ) external {
        LibMetaTx.authorize(
            principal,
            keccak256(
                abi.encode(
                    DEREGISTER_ENTITY_TYPEHASH,
                    principal,
                    registrationId,
                    entityType,
                    LibMetaTx.nonceOf(principal),
                    deadline
                )
            ),
            deadline,
            signature
        );
        LibEntityRegistryOps.deregister(principal, registrationId, entityType);
    }
}
