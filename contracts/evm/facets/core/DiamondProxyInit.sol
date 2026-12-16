// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

// EIP-1967 implementation slot: bytes32(uint256(keccak256("eip1967.proxy.implementation")) - 1).
bytes32 constant EIP1967_IMPLEMENTATION_SLOT = 0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;

/// @notice diamondCut `_init` that points the EIP-1967 slot at the DiamondABI stub for explorers; nothing reads it.
contract DiamondProxyInit {
    event Upgraded(address indexed implementation);

    address private immutable self = address(this);

    /// Delegatecalled by an empty diamondCut([], this, abi.encodeCall(init, (stub))).
    function init(address impl) external {
        require(address(this) != self, "DiamondProxyInit: delegatecall only");
        require(impl.code.length > 0, "DiamondProxyInit: impl has no code");
        assembly {
            sstore(EIP1967_IMPLEMENTATION_SLOT, impl)
        }
        emit Upgraded(impl);
    }

    /// Rollback: empties the slot again.
    function clear() external {
        require(address(this) != self, "DiamondProxyInit: delegatecall only");
        assembly {
            sstore(EIP1967_IMPLEMENTATION_SLOT, 0)
        }
        emit Upgraded(address(0));
    }
}
