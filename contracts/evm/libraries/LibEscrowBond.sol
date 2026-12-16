// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

/// @title LibEscrowBond
/// @notice Paying a bond from escrow (EscrowBondFacet): the attester, the
/// EIP-712 types and the re-entry lock. The per-owner nonce is
/// LibLedger.Account.bondNonce.
///
/// Own diamond storage slot. Append-only once deployed.
library LibEscrowBond {
    bytes32 internal constant POSITION = keccak256("telegraph.escrowbond.v1");
    /// Transient: set while a payment runs.
    bytes32 internal constant LOCK = keccak256("telegraph.escrowbond.lock");
    /// The most a deadline may be past block.timestamp when the payment runs; not a bound on when it was signed.
    uint256 internal constant MAX_TTL = 1 hours;

    bytes32 internal constant PAYMENT_TYPEHASH = keccak256(
        "BondFromEscrow(address owner,address registrant,uint256 amount,bytes32 callHash,uint256 nonce,uint256 deadline)"
    );
    /// The attester signs the payment wrapped in its own type, so its
    /// signature is never also an owner's.
    bytes32 internal constant ATTESTATION_TYPEHASH = keccak256(
        "BondAttestation(BondFromEscrow payment)BondFromEscrow(address owner,address registrant,uint256 amount,bytes32 callHash,uint256 nonce,uint256 deadline)"
    );

    /// What the escrow owner signs.
    struct BondFromEscrow {
        address owner; // whose escrow pays
        address registrant; // who sends the registration (msg.sender)
        uint256 amount; // USDC base units moved from escrow into the bond
        bytes32 callHash; // keccak256 of the registration calldata
        uint256 nonce; // the owner's bondNonce
        uint256 deadline; // unix seconds
    }

    struct Layout {
        address attester; // the node key that co-signs; 0 = off
    }

    function layout() internal pure returns (Layout storage l) {
        bytes32 position = POSITION;
        assembly {
            l.slot := position
        }
    }

    function paymentHash(BondFromEscrow calldata p) internal pure returns (bytes32) {
        return keccak256(abi.encode(PAYMENT_TYPEHASH, p.owner, p.registrant, p.amount, p.callHash, p.nonce, p.deadline));
    }

    function attestationHash(bytes32 payment) internal pure returns (bytes32) {
        return keccak256(abi.encode(ATTESTATION_TYPEHASH, payment));
    }

    function enter() internal {
        bytes32 s = LOCK;
        uint256 v;
        assembly {
            v := tload(s)
        }
        require(v == 0, "bond: re-entered");
        assembly {
            tstore(s, 1)
        }
    }

    function exit() internal {
        bytes32 s = LOCK;
        assembly {
            tstore(s, 0)
        }
    }
}
