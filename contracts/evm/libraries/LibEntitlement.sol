// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

/// @title LibEntitlement
/// @notice Storage and hashing for the cumulative entitlement roots, in USDC.
///
/// The node commits the roots, and the totals the contract needs to check them,
/// into one Protocol_State_Root. That hash is what submitEpoch receives as
/// `merkleRoot`, so the roots are covered by the same authorization and the same
/// epoch block hash as the rest of the epoch. EntitlementFacet then accepts the
/// roots only when they hash to a settled epoch's root.
///
/// Own diamond storage slot. Append-only once deployed.
library LibEntitlement {
    bytes32 internal constant POSITION = keccak256("telegraph.entitlement.storage.v4");

    /// Domain tag leading the Protocol_State_Root preimage. Bump the version if
    /// the Roots layout ever changes (V5: USDC only).
    bytes32 internal constant PSR_DOMAIN = keccak256("TELEGRAPH_PROTOCOL_STATE_ROOT_V5");

    /// Seconds roots wait if the owner never set a delay, off the test chains:
    /// a diamond deployed without the setting still has a veto window.
    uint64 internal constant DEFAULT_DELAY = 6 hours;

    /// Everything a Protocol_State_Root commits to. All totals are lifetime sums
    /// in USDC base units and never decrease.
    struct Roots {
        /// Miner_Entitlement_Root: leaves (registrationId, lifetime USDC).
        bytes32 minerRoot;
        /// Sum of every miner leaf.
        uint256 minerTotal;
        /// Miner USDC no miner was attributed, moved to the Treasury.
        uint256 minerToTreasury;
        /// Evaluator_Entitlement_Root: leaves (recipient, lifetime USDC).
        bytes32 evaluatorRoot;
        uint256 evaluatorTotal;
        /// Evaluator USDC with no owner, moved to the Treasury.
        uint256 evaluatorToTreasury;
        /// Canonical_Evaluator_Root. Committed for audit; no contract reads it.
        bytes32 canonicalEvaluatorRoot;
        /// Root of the epoch block's body (pkg/block). Committed so the off-chain
        /// block is the auditable record of the epoch; no contract reads it.
        bytes32 blockDataRoot;
    }

    struct Layout {
        Roots current;
        /// Epoch whose Protocol_State_Root `current` was accepted from.
        uint256 publishedEpoch;
        bool published;
        /// Lifetime USDC already paid, per participant.
        mapping(uint256 => uint256) minerWithdrawn;
        mapping(address => uint256) evaluatorWithdrawn;
        /// Σ paid per class; a claim may never take a class past its
        /// committed total.
        uint256 minerClaimed;
        uint256 evaluatorClaimed;
        /// When each epoch's roots were first proposed (0 = never). Each epoch
        /// has its own clock, set once: proposing a newer epoch never delays
        /// an older proposal, so neither the node's own cadence nor a griefer
        /// re-proposing can keep roots from becoming claimable.
        mapping(uint256 => uint64) proposedAt;
        /// Seconds between proposing roots and their becoming claimable.
        /// 0 = the default: DEFAULT_DELAY, or immediately on a test chain.
        uint64 activationDelay;
        /// Epochs whose roots an owner vetoed; they can never be activated.
        mapping(uint256 => bool) vetoed;
        /// State_Sequence at which `publishedEpoch` settled. Newer roots are
        /// judged by settlement order, not epoch id.
        uint256 publishedSequence;
        /// Roots of every epoch settled at or below this State_Sequence are
        /// vetoed (EntitlementFacet.vetoEntitlementRootsThrough, audit F-06).
        uint256 vetoedThroughSequence;
    }

    function layout() internal pure returns (Layout storage l) {
        bytes32 position = POSITION;
        assembly {
            l.slot := position
        }
    }

    /// The delay in force: a stored 0 skips the veto only on a test chain.
    function delay(Layout storage e) internal view returns (uint64 d) {
        d = e.activationDelay;
        if (d == 0 && block.chainid != 31337 && block.chainid != 11155111 && block.chainid != 84532) {
            d = DEFAULT_DELAY;
        }
    }

    function protocolStateRoot(Roots memory r) internal pure returns (bytes32) {
        return keccak256(abi.encode(PSR_DOMAIN, r));
    }

    /// Leaf of the miner tree. Double-hashed (OpenZeppelin's convention) so a
    /// 64-byte internal node can never be passed off as a leaf.
    function minerLeaf(uint256 registrationId, uint256 lifetime) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(registrationId, lifetime))));
    }

    /// Leaf of the evaluator tree.
    function accountLeaf(address recipient, uint256 lifetime) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(recipient, lifetime))));
    }
}
