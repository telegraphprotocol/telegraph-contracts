// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

/// Test-only stand-in for the owner Safe: a contract that runs a batch of
/// calls for its one signer, as a Safe does once its threshold has signed
/// (scripts/mainnet/safe-upgrade-rehearsal.sh).
contract OwnerMock {
    address public immutable signer;

    constructor(address signer_) {
        signer = signer_;
    }

    function exec(address[] calldata to, bytes[] calldata data) external {
        require(msg.sender == signer, "not the signer");
        for (uint256 i = 0; i < to.length; i++) {
            (bool ok, bytes memory ret) = to[i].call(data[i]);
            if (!ok) {
                assembly {
                    revert(add(ret, 32), mload(ret))
                }
            }
        }
    }
}
