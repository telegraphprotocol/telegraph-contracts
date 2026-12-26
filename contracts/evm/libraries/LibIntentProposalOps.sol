// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibProtocolFees.sol";
import "./LibDiamond.sol";
import "./LibIntentCatalog.sol";
import "./LibMinerBond.sol";

/// @title LibIntentProposalOps
/// @notice The bodies of IntentCatalogFacet's proposals: anyone proposes an
/// intent with a bond, the admin approves (it lands through
/// LibIntentSpecOps.addIntent) or rejects it. See LibIntentCatalog for the model. A linked library run
/// through delegatecall, on the diamond's storage and with the caller's
/// msg.sender; split from LibCanonicalIntentOps only so each deploys in one
/// transaction under EIP-7825.
library LibIntentProposalOps {
    // Same signatures as the facets', so the logs are identical.
    event IntentProposed(
        string intent, address indexed proposer, string description, LibIntentCatalog.Spec spec, uint256 bond
    );
    event IntentProposalResolved(string intent, address indexed proposer, uint8 outcome, uint256 bondReturned);
    event IntentProposalParamsSet(uint64 proposalUsd, bool keepBondOnReject);
    event MinerBondReleased(address indexed miner, uint256 usdc, uint64 unlockAt);

    /// IntentProposalResolved outcomes.
    uint8 internal constant APPROVED = 1;
    uint8 internal constant REJECTED = 2;
    uint8 internal constant WITHDRAWN = 3;

    /// @notice Propose an intent. Proposing again while it is pending edits
    /// the proposal (only its proposer can, and no further bond is taken).
    function proposeIntent(string calldata intent, string calldata description, LibIntentCatalog.Spec calldata spec)
        external
    {
        bytes32 key = keccak256(bytes(intent));
        require(!DiamondStorage.getStorage().isCanonicalIntentSet[key], "IntentCatalog: intent exists");
        LibIntentCatalog.checkIntent(intent, description, spec);
        LibIntentCatalog.Layout storage l = LibIntentCatalog.layout();
        LibIntentCatalog.Proposal storage p = l.proposals[key];
        if (p.proposer == address(0)) {
            p.proposer = msg.sender;
            p.bond = LibMinerBond.post(LibMinerBond.layout(), msg.sender, l.proposalUsd);
        } else {
            require(p.proposer == msg.sender, "IntentCatalog: proposed by someone else");
        }
        p.description = description;
        LibIntentCatalog.store(p.spec, spec);
        emit IntentProposed(intent, msg.sender, description, spec, p.bond);
    }

    function withdrawProposal(string calldata intent) external {
        (address proposer, uint256 bond) = _takeProposal(intent);
        require(proposer == msg.sender, "IntentCatalog: not your proposal");
        _returnBond(proposer, bond);
        emit IntentProposalResolved(intent, proposer, WITHDRAWN, bond);
    }

    /// @notice Approval, in IntentCatalogFacet.approveIntent's order: take the
    /// proposal (admin), add the intent with the description and spec the
    /// admin settles on (LibIntentSpecOps.addIntent), then this returns
    /// the bond. One transaction: a failed add reverts the take too.
    function takeForApproval(string calldata intent) external returns (address proposer, uint256 bond) {
        _onlyAdmin();
        return _takeProposal(intent);
    }

    function finishApproval(string calldata intent, address proposer, uint256 bond) external {
        _onlyAdmin();
        _returnBond(proposer, bond);
        emit IntentProposalResolved(intent, proposer, APPROVED, bond);
    }

    /// @notice Reject a proposal. The bond goes back unless keepBondOnReject,
    /// in which case it stops being owed and the treasury can take it.
    function rejectIntent(string calldata intent) external {
        _onlyAdmin();
        (address proposer, uint256 bond) = _takeProposal(intent);
        uint256 returned;
        if (LibIntentCatalog.layout().keepBondOnReject) {
            LibMinerBond.layout().total -= bond;
            // The forfeited bond is the treasury's: accrue it, or it strands out of
            // protocolFeesOwed and counts as unobligated free USDC that ledger
            // activations spend as x402 credits (report 2026-12-23, Juhan F-03 / Aghazie F3).
            LibProtocolFees.accrue(bond);
        } else {
            _returnBond(proposer, bond);
            returned = bond;
        }
        emit IntentProposalResolved(intent, proposer, REJECTED, returned);
    }

    function setIntentProposalParams(uint64 proposalUsd, bool keepBondOnReject) external {
        _onlyAdmin();
        LibIntentCatalog.Layout storage l = LibIntentCatalog.layout();
        (l.proposalUsd, l.keepBondOnReject) = (proposalUsd, keepBondOnReject);
        emit IntentProposalParamsSet(proposalUsd, keepBondOnReject);
    }

    function _onlyAdmin() private view {
        LibDiamond.enforceIsContractOwner();
    }

    function _takeProposal(string calldata intent) private returns (address proposer, uint256 bond) {
        LibIntentCatalog.Proposal storage p = LibIntentCatalog.layout().proposals[keccak256(bytes(intent))];
        proposer = p.proposer;
        require(proposer != address(0), "IntentCatalog: no pending proposal");
        bond = p.bond;
        delete LibIntentCatalog.layout().proposals[keccak256(bytes(intent))];
    }

    /// Withdrawable with withdrawMinerBond after the release delay.
    function _returnBond(address to, uint256 bond) private {
        if (bond == 0) return;
        emit MinerBondReleased(to, bond, LibMinerBond.release(LibMinerBond.layout(), to, bond));
    }
}
