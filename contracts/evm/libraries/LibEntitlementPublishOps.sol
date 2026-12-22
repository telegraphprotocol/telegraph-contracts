// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibEpochMeta.sol";
import "./LibEntitlement.sol";
import "./LibRevenue.sol";
import "./LibProtocolFees.sol";
import "./LibPause.sol";
import "./LibLedgerActivationOps.sol";
import "./LibRootAttest.sol";

/// @title LibEntitlementPublishOps
/// @notice The bodies of EntitlementFacet's root publishing: propose a settled
/// epoch's roots, activate them after the delay, and every aggregate check that
/// bounds a wrong root. A linked library run through delegatecall on the
/// diamond's storage; separate only so the facet deploys in one transaction
/// under EIP-7825.
library LibEntitlementPublishOps {
    // Same signatures as EntitlementFacet's, so the logs are identical.
    event EntitlementRootsPublished(
        uint256 indexed epochId, bytes32 protocolStateRoot, LibEntitlement.Roots roots, uint256 toTreasury
    );
    event EntitlementRootsProposed(uint256 indexed epochId, bytes32 protocolStateRoot, uint64 activatesAt);

    /// @notice publishEntitlementRoots, before the gas refund.
    function propose(uint256 epochId, LibEntitlement.Roots calldata r) external {
        LibPause.whenNotPaused();
        bytes32 psr = _settledRoot(epochId, r);
        LibEntitlement.Layout storage e = LibEntitlement.layout();
        _check(e, r);

        uint64 delay = LibEntitlement.delay(e);
        if (delay == 0) {
            _activate(e, epochId, r, psr);
            return;
        }
        require(e.proposedAt[epochId] == 0, "roots already proposed");
        e.proposedAt[epochId] = uint64(block.timestamp);
        emit EntitlementRootsProposed(epochId, psr, uint64(block.timestamp) + delay);
    }

    /// @notice activateEntitlementRoots, before the gas refund. Activates the
    /// epoch's ledger root first when it is due, so one tx does both.
    function activate(uint256 epochId, LibEntitlement.Roots calldata r) external {
        LibPause.whenNotPaused();
        LibLedgerActivationOps.activateEpoch(epochId);
        bytes32 psr = _settledRoot(epochId, r);
        LibEntitlement.Layout storage e = LibEntitlement.layout();
        uint64 at = e.proposedAt[epochId];
        require(at != 0, "roots not proposed");
        require(block.timestamp >= uint256(at) + LibEntitlement.delay(e), "activation delay not over");
        require(LibRootAttest.verified(LibEpochMeta.stateSequence(epochId)), "roots not verified");
        _check(e, r);
        _activate(e, epochId, r, psr);
    }

    /// @dev Internal, so EntitlementFacet's entitlementProposal view reads the
    /// same rule activation enforces.
    function _isVetoed(LibEntitlement.Layout storage e, uint256 epochId) internal view returns (bool) {
        uint256 seq = LibEpochMeta.stateSequence(epochId);
        return e.vetoed[epochId] || (seq != 0 && seq <= e.vetoedThroughSequence);
    }

    /// @dev The roots must be the preimage of a settled epoch's root, newer
    /// than the live roots, and not vetoed.
    function _settledRoot(uint256 epochId, LibEntitlement.Roots calldata r) private view returns (bytes32 psr) {
        require(LibEpochMeta.settled(epochId), "epoch not settled");
        psr = LibEntitlement.protocolStateRoot(r);
        require(
            psr == DiamondStorage.getStorage().epochMerkleRoot[epochId],
            "roots do not match the settled Protocol_State_Root"
        );
        LibEntitlement.Layout storage e = LibEntitlement.layout();
        require(!_isVetoed(e, epochId), "epoch roots vetoed");
        // Settlement order (State_Sequence), not epoch id: submitEpoch accepts
        // ids in any order, so an id says nothing about which state is newer.
        require(
            !e.published || LibEpochMeta.stateSequence(epochId) > e.publishedSequence, "not newer than the published roots"
        );
    }

    /// @dev Lifetime totals never fall, and no class ever commits more than the
    /// USDC split to it. These are the payout limits: a wrong root can move
    /// money only within a class and only up to what was really collected.
    function _check(LibEntitlement.Layout storage e, LibEntitlement.Roots memory r) private view {
        LibEntitlement.Roots storage c = e.current;
        require(
            r.minerTotal >= c.minerTotal && r.minerToTreasury >= c.minerToTreasury
                && r.evaluatorTotal >= c.evaluatorTotal && r.evaluatorToTreasury >= c.evaluatorToTreasury,
            "entitlement total decreased"
        );
        LibRevenue.Layout storage rev = LibRevenue.layout();
        require(r.minerTotal + r.minerToTreasury <= rev.minerIn, "miner total exceeds collected USDC");
        require(r.evaluatorTotal + r.evaluatorToTreasury <= rev.evaluatorIn, "evaluator total exceeds collected USDC");
    }

    function _activate(LibEntitlement.Layout storage e, uint256 epochId, LibEntitlement.Roots memory r, bytes32 psr)
        private
    {
        LibEntitlement.Roots storage c = e.current;
        // What no one can claim (no owner for a share, rounding) is the Treasury's.
        uint256 toTreasury = (r.minerToTreasury - c.minerToTreasury) + (r.evaluatorToTreasury - c.evaluatorToTreasury);

        e.current = r;
        e.publishedEpoch = epochId;
        e.publishedSequence = LibEpochMeta.stateSequence(epochId);
        e.published = true;

        if (toTreasury > 0) {
            LibRevenue.layout().unclaimed -= toTreasury;
            LibProtocolFees.accrue(toTreasury);
        }

        emit EntitlementRootsPublished(epochId, psr, r, toTreasury);
    }
}
