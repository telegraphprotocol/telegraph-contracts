// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../evm/facets/SettlementFacet.sol";
import "../evm/facets/JobFacet.sol";
import "../evm/facets/IntentCatalogFacet.sol";
import "../evm/facets/ValidatorRegistryFacet.sol";
import "../evm/facets/EntitlementFacet.sol";
import "../evm/facets/RevenueFacet.sol";
import "../evm/facets/LedgerFacet.sol";
import "../evm/facets/LedgerChallengeFacet.sol";
import "../evm/facets/EscrowBondFacet.sol";
import "../evm/facets/AdminImportFacet.sol";
import "../evm/facets/MinerLifecycleFacet.sol";

/// Single source of truth for these three facets' selector lists. Shared by
/// DeployLocal.s.sol, DeployProd.s.sol, and UpgradeToValidatorRegistry.s.sol,
/// which used to each hand-maintain their own copy — a function added to or
/// removed from one of these facets only had to be missed in one of the
/// three copies to leave it unreachable (or a stale selector dangling) on a
/// live diamond with no compile-time signal. That already happened once:
/// indexOf was missing from both deploy scripts' copies until it was caught
/// while writing the upgrade script (audit 2026-09-11).
library FacetSelectors {
    /// The settlement selectors a pre-chain diamond already has routed, less
    /// the three v1 miner-claim functions whitepaper v2 removed (see
    /// getRemovedSettlementSelectors). Split from getEpochChainSelectors so an
    /// upgrade can Replace exactly these and Add the new ones: a Replace on a
    /// selector the diamond has never seen reverts ("Can't remove function
    /// that doesn't exist").
    function getSettlementCoreSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](11);
        s[0] = SettlementFacet.submitEpoch.selector;
        s[1] = SettlementFacet.epochSettled.selector;
        s[2] = SettlementFacet.epochMerkleRoot.selector;
        s[3] = SettlementFacet.epochTotalUSDC.selector;
        s[4] = SettlementFacet.epochNetUSDC.selector;
        s[5] = SettlementFacet.setMinerPayoutAddress.selector;
        s[6] = SettlementFacet.getMinerPayoutAddress.selector;
        s[7] = SettlementFacet.setSettlementOracle.selector;
        s[8] = SettlementFacet.settlementOracle.selector;
        s[9] = SettlementFacet.minerPayout.selector;
        s[10] = SettlementFacet.nextEpochToSettle.selector;
        return s;
    }

    /// The v1 miner-claim functions whitepaper v2 H.6 replaced: they priced a
    /// miner's lifetime unclaimed USDC at one epoch's swap rate. Miners now
    /// claim lifetime MACHINA from EntitlementFacet. An upgrade of a diamond
    /// that still routes these must Remove them. Signature strings, because
    /// the functions no longer exist to take `.selector` from.
    function getRemovedSettlementSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](3);
        s[0] = bytes4(keccak256("claimRewards(uint256,uint256,uint256,bytes32[])"));
        s[1] = bytes4(keccak256("getClaimable(uint256,uint256,uint256,bytes32[])"));
        s[2] = bytes4(keccak256("withdrawnAmount(bytes32)"));
        return s;
    }

    /// The epoch block hash chain views (LibEpochChain, pkg/consensus/selection).
    /// submitEpoch writes the chain whether or not these are routed; without
    /// them the node still settles but logs a warning and mirrors an empty
    /// block_hash.
    function getEpochChainSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](3);
        s[0] = SettlementFacet.epochBlockHashOf.selector;
        s[1] = SettlementFacet.latestBlockHash.selector;
        s[2] = SettlementFacet.stateSequence.selector;
        return s;
    }

    /// Every SettlementFacet selector, for a brand-new diamond where a single
    /// Add is safe. An existing diamond must use the two lists above instead.
    function getSettlementSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory core = getSettlementCoreSelectors();
        bytes4[] memory chain = getEpochChainSelectors();
        bytes4[] memory safety = getPauseSelectors();
        bytes4[] memory s = new bytes4[](core.length + chain.length + safety.length + 2);
        uint256 n;
        for (uint256 i = 0; i < core.length; i++) {
            s[n++] = core[i];
        }
        for (uint256 i = 0; i < chain.length; i++) {
            s[n++] = chain[i];
        }
        for (uint256 i = 0; i < safety.length; i++) {
            s[n++] = safety[i];
        }
        // Block pacing (audit D-C06).
        s[n++] = SettlementFacet.setMinBlockSpacing.selector;
        s[n++] = SettlementFacet.minBlockSpacing.selector;
        return s;
    }

    /// LedgerFacet: deposits, the withdraw flow, charge limits, the cap, the
    /// USDC token, ledger activation and the views (LibLedger).
    function getLedgerSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](25);
        s[21] = LedgerFacet.executeWithdrawFallback.selector;
        s[22] = LedgerFacet.setLedgerGuardian.selector;
        s[23] = LedgerFacet.ledgerGuardian.selector;
        s[24] = LedgerFacet.guardianHalt.selector;
        s[0] = LedgerFacet.depositUSDC.selector;
        s[1] = LedgerFacet.depositUSDCFor.selector;
        s[2] = LedgerFacet.requestWithdraw.selector;
        s[3] = LedgerFacet.cancelWithdraw.selector;
        s[4] = LedgerFacet.executeWithdraw.selector;
        s[5] = LedgerFacet.setMyChargeLimit.selector;
        s[6] = LedgerFacet.setDefaultChargeLimit.selector;
        s[7] = LedgerFacet.setLedgerChargeCap.selector;
        s[8] = LedgerFacet.setUSDCToken.selector;
        s[9] = LedgerFacet.activateLedger.selector;
        s[10] = LedgerFacet.ledgerAccount.selector;
        s[11] = LedgerFacet.pendingWithdrawal.selector;
        s[12] = LedgerFacet.withdrawalStatus.selector;
        s[13] = LedgerFacet.ledgerRoot.selector;
        s[14] = LedgerFacet.activeLedgerRoot.selector;
        s[15] = LedgerFacet.ledgerRootState.selector;
        s[16] = LedgerFacet.ledgerTotals.selector;
        s[17] = LedgerFacet.ledgerBalance.selector;
        s[18] = LedgerFacet.chargeLimitOf.selector;
        s[19] = LedgerFacet.challengeLimitOf.selector;
        s[20] = LedgerFacet.ledgerHeaderHash.selector;
        return s;
    }

    /// LedgerChallengeFacet's six fraud proofs (TASKS §1.1 v2).
    function getLedgerChallengeSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](6);
        s[0] = LedgerChallengeFacet.challengeLimit.selector;
        s[1] = LedgerChallengeFacet.challengeOverdrawn.selector;
        s[2] = LedgerChallengeFacet.challengeDecrease.selector;
        s[3] = LedgerChallengeFacet.challengeOrder.selector;
        s[4] = LedgerChallengeFacet.challengeShape.selector;
        s[5] = LedgerChallengeFacet.challengeSum.selector;
        return s;
    }

    /// The owner's emergency stop (LibPause, audit F-03); pause and unpause apart for the tiers.
    function getPauseSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](3);
        s[0] = SettlementFacet.pause.selector;
        s[1] = SettlementFacet.paused.selector;
        s[2] = SettlementFacet.unpause.selector;
        return s;
    }

    /// The intent catalog's spec-carrying calls, split from MinerRegistryFacet
    /// to fit EIP-7825 (prefixes and the rest stay there).
    function getIntentCatalogSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](28);
        s[27] = IntentCatalogFacet.registerIntentApproved.selector;
        s[24] = IntentCatalogFacet.approveBootstrapEvaluator.selector;
        s[25] = IntentCatalogFacet.revokeBootstrapEvaluator.selector;
        s[26] = IntentCatalogFacet.hasBootstrapEvaluator.selector;
        s[21] = IntentCatalogFacet.suspendIntent.selector;
        s[22] = IntentCatalogFacet.resumeIntent.selector;
        s[23] = IntentCatalogFacet.isIntentSuspended.selector;
        s[17] = IntentCatalogFacet.getIntentVersion.selector;
        s[18] = IntentCatalogFacet.getIntentSpecAt.selector;
        s[19] = IntentCatalogFacet.getIntentDescriptionAt.selector;
        s[20] = IntentCatalogFacet.indexIntents.selector;
        s[16] = IntentCatalogFacet.retireIntent.selector;
        s[14] = IntentCatalogFacet.specFingerprint.selector;
        s[15] = IntentCatalogFacet.intentWithSpec.selector;
        s[10] = IntentCatalogFacet.registerIntent.selector;
        s[11] = IntentCatalogFacet.setRegisterIntentUsd.selector;
        s[12] = IntentCatalogFacet.registerIntentUsd.selector;
        s[13] = IntentCatalogFacet.getIntentCreator.selector;
        s[0] = IntentCatalogFacet.getIntentSpec.selector;
        s[1] = IntentCatalogFacet.getIntentProposal.selector;
        s[2] = IntentCatalogFacet.intentProposalParams.selector;
        s[3] = IntentCatalogFacet.addIntent.selector;
        s[4] = IntentCatalogFacet.addIntents.selector;
        s[5] = IntentCatalogFacet.proposeIntent.selector;
        s[6] = IntentCatalogFacet.withdrawProposal.selector;
        s[7] = IntentCatalogFacet.approveIntent.selector;
        s[8] = IntentCatalogFacet.rejectIntent.selector;
        s[9] = IntentCatalogFacet.setIntentProposalParams.selector;
        return s;
    }

    function getJobSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](23);
        s[22] = JobFacet.callbackFeeOf.selector;
        s[21] = JobFacet.callbackFee.selector;
        s[20] = JobFacet.setCallbackFee.selector;
        s[19] = JobFacet.jobFailFee.selector; // what failJob keeps, for the node's log
        s[18] = JobFacet.resolveJobMessage.selector; // what the quorum signs for resolveJob
        s[17] = JobFacet.resolveJob.selector; // a job paying every miner its answer uses
        s[15] = JobFacet.jobFailMessage.selector; // what the quorum signs to fail a job
        s[14] = JobFacet.failJob.selector; // the quorum fails a job no miner answered; refunds
        s[13] = JobFacet.createJobForMiner.selector; // a direct call naming a miner
        s[12] = JobFacet.createJobAndPay.selector; // paid in the call, not from escrow
        s[11] = JobFacet.createJobCapped.selector; // createJob with a price limit (audit D-C07)
        s[10] = JobFacet.jobMessage.selector; // what the quorum signs to resolve a job
        s[0] = JobFacet.createJob.selector;
        s[1] = JobFacet.cancelJob.selector;
        s[2] = JobFacet.transitionToTerminal.selector;
        s[3] = JobFacet.setJobBasePrice.selector;
        s[4] = JobFacet.getJob.selector;
        s[5] = JobFacet.getJobOutput.selector;
        s[6] = JobFacet.jobsByAgent.selector;
        s[7] = JobFacet.jobCount.selector;
        s[8] = JobFacet.getJobBasePrice.selector;
        s[9] = JobFacet.totalJobBudget.selector;
        s[16] = JobFacet.jobRingSize.selector;
        return s;
    }

    /// The 8 selectors UpgradeToValidatorRegistry.s.sol actually cut into a
    /// live diamond (TEL-33/TEL-40), back when it ran -- recomputeActiveSet
    /// did not exist yet (added later, b1f10a7). Split out from
    /// getValidatorRegistrySelectors below so UpgradeToValidatorUnbonding.s.sol
    /// can Replace exactly these (picking up the audit 2026-09-15 fixes to
    /// registerValidatorProfile's eviction logic) without touching a
    /// selector that was never Added in the first place -- LibDiamond's
    /// replaceFunctions -> removeFunction reverts ("Can't remove function
    /// that doesn't exist") if it were included here.
    function getValidatorRegistryCoreSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](8);
        s[0] = ValidatorRegistryFacet.registerValidatorProfile.selector;
        s[1] = ValidatorRegistryFacet.rotateOperatorKey.selector;
        s[2] = ValidatorRegistryFacet.getActiveValidators.selector;
        s[3] = ValidatorRegistryFacet.isActiveValidator.selector;
        s[4] = ValidatorRegistryFacet.pubkeyOf.selector;
        s[5] = ValidatorRegistryFacet.tau.selector;
        s[6] = ValidatorRegistryFacet.setBLSBypass.selector;
        s[7] = ValidatorRegistryFacet.indexOf.selector;
        return s;
    }

    /// The 9 selectors that do not exist yet on a diamond that only ever
    /// got the original 8-selector cut: recomputeActiveSet (new in
    /// b1f10a7, once submitEpoch started calling it), the 4
    /// unbonding/withdraw entry points (TEL-40, audit 2026-09-15),
    /// validatorSetId (the frozen set's Validator_Set_ID, which the node
    /// reads before every signed submission), the registration switch
    /// and its view, and the BLS bypass view. All 9 must be Added, not Replaced.
    function getValidatorUnbondingSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](9);
        s[0] = ValidatorRegistryFacet.recomputeActiveSet.selector;
        s[1] = ValidatorRegistryFacet.initiateUnbond.selector;
        s[2] = ValidatorRegistryFacet.cancelUnbond.selector;
        s[3] = ValidatorRegistryFacet.withdraw.selector;
        s[4] = ValidatorRegistryFacet.pendingUnbond.selector;
        s[5] = ValidatorRegistryFacet.validatorSetId.selector;
        s[6] = ValidatorRegistryFacet.setValidatorRegistrationOpen.selector;
        s[7] = ValidatorRegistryFacet.validatorRegistrationOpen.selector;
        s[8] = ValidatorRegistryFacet.blsBypass.selector;
        return s;
    }

    /// Full 18-selector set (core, unbonding, and validatorMinStake, the
    /// stake LibParams requires), used by DeployLocal.s.sol/DeployProd.s.sol for
    /// a brand-new diamond that has never had ValidatorRegistryFacet cut in
    /// before (a single Add of everything is safe there). An upgrade of an
    /// already-migrated diamond must NOT Add this whole list at once --
    /// see getValidatorRegistryCoreSelectors/getValidatorUnbondingSelectors
    /// and UpgradeToValidatorUnbonding.s.sol instead.
    function getValidatorRegistrySelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory core = getValidatorRegistryCoreSelectors();
        bytes4[] memory unbonding = getValidatorUnbondingSelectors();
        bytes4[] memory handoff = getValidatorHandoffSelectors();
        bytes4[] memory s = new bytes4[](core.length + unbonding.length + handoff.length + 3);
        for (uint256 i = 0; i < core.length; i++) {
            s[i] = core[i];
        }
        for (uint256 i = 0; i < unbonding.length; i++) {
            s[core.length + i] = unbonding[i];
        }
        for (uint256 i = 0; i < handoff.length; i++) {
            s[core.length + unbonding.length + i] = handoff[i];
        }
        s[s.length - 3] = ValidatorRegistryFacet.validatorMinStake.selector;
        s[s.length - 2] = ValidatorRegistryFacet.approveValidatorSeat.selector;
        s[s.length - 1] = ValidatorRegistryFacet.validatorSeatApproved.selector;
        return s;
    }

    /// The manager key's own operations, the handoff (AUD-19) and the
    /// validator's description: new to every diamond, so Added on upgrade.
    function getValidatorHandoffSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](6);
        s[5] = ValidatorRegistryFacet.approveOperatorManager.selector;
        s[0] = ValidatorRegistryFacet.proposeManager.selector;
        s[1] = ValidatorRegistryFacet.acceptManager.selector;
        s[2] = ValidatorRegistryFacet.proposedManager.selector;
        s[3] = ValidatorRegistryFacet.setValidatorDescription.selector;
        s[4] = ValidatorRegistryFacet.validatorDescription.selector;
        return s;
    }

    /// EntitlementFacet: the Protocol_State_Root-bound entitlement roots and the
    /// USDC claims.
    function getEntitlementSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](15);
        s[12] = EntitlementFacet.attestRootsThrough.selector;
        s[13] = EntitlementFacet.approveRootsThrough.selector;
        s[14] = EntitlementFacet.rootsVerifiedThrough.selector;
        s[0] = EntitlementFacet.publishEntitlementRoots.selector;
        s[1] = EntitlementFacet.claimMinerEntitlement.selector;
        s[2] = EntitlementFacet.claimEvaluatorEntitlement.selector;
        s[3] = EntitlementFacet.entitlementRoots.selector;
        s[4] = EntitlementFacet.protocolStateRootOf.selector;
        s[5] = EntitlementFacet.entitlementWithdrawn.selector;
        s[6] = EntitlementFacet.entitlementClaimed.selector;
        s[7] = EntitlementFacet.activateEntitlementRoots.selector;
        s[8] = EntitlementFacet.vetoEntitlementRoots.selector;
        s[9] = EntitlementFacet.setEntitlementActivationDelay.selector;
        s[10] = EntitlementFacet.entitlementProposal.selector;
        s[11] = EntitlementFacet.vetoEntitlementRootsThrough.selector;
        return s;
    }

    /// RevenueFacet: what was collected and how it was split.
    function getRevenueSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](8);
        s[7] = RevenueFacet.adapterBps.selector;
        s[0] = RevenueFacet.revenuePools.selector;
        s[1] = RevenueFacet.periodCount.selector;
        s[2] = RevenueFacet.periodAt.selector;
        s[3] = RevenueFacet.periodJobs.selector;
        s[4] = RevenueFacet.periodRepaidUSDC.selector;
        s[5] = RevenueFacet.pendingJobUSDC.selector;
        s[6] = RevenueFacet.pendingRepaidUSDC.selector;
        return s;
    }

    /// EscrowBondFacet: pay a registration bond from escrow.
    function getEscrowBondSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](5);
        s[0] = EscrowBondFacet.payBondFromEscrow.selector;
        s[1] = EscrowBondFacet.setBondAttester.selector;
        s[2] = EscrowBondFacet.bondFromEscrowConfig.selector;
        s[3] = EscrowBondFacet.bondNonce.selector;
        s[4] = EscrowBondFacet.bondFromEscrowDigests.selector;
        return s;
    }

    /// MinerLifecycleFacet: re-register and transfer a miner's id.
    function getMinerLifecycleSelectors() internal pure returns (bytes4[] memory s) {
        s = new bytes4[](5);
        s[0] = MinerLifecycleFacet.reregisterMiner.selector;
        s[1] = MinerLifecycleFacet.reregisterMinerFor.selector;
        s[2] = MinerLifecycleFacet.offerMiner.selector;
        s[3] = MinerLifecycleFacet.acceptMiner.selector;
        s[4] = MinerLifecycleFacet.minerOffer.selector;
    }

    /// AdminImportFacet: Sepolia only (AdminImport.s.sol); DeployProd never routes it.
    function getAdminImportSelectors() internal pure returns (bytes4[] memory s) {
        s = new bytes4[](5);
        s[0] = AdminImportFacet.importWasms.selector;
        s[1] = AdminImportFacet.importMinersAdmin.selector;
        s[2] = AdminImportFacet.closeAdminImport.selector;
        s[3] = AdminImportFacet.adminImportOpen.selector;
        s[4] = AdminImportFacet.forceSetUSDCToken.selector;
    }
}
