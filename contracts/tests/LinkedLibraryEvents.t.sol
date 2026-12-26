// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import "forge-std/Test.sol";
import "../evm/facets/AdminFacet.sol";
import "../evm/facets/MinerRegistryFacet.sol";
import "../evm/facets/MinerLifecycleFacet.sol";
import "../evm/facets/IntentCatalogFacet.sol";
import "../evm/facets/IntentRegistryFacet.sol";
import "../evm/facets/SettlementFacet.sol";
import "../evm/facets/ValidatorRegistryFacet.sol";
import "../evm/facets/EntitlementFacet.sol";
import "../evm/facets/RevenueFacet.sol";
import "../evm/interfaces/IIntentEvents.sol";
import "../evm/libraries/LibDiamond.sol";
import "../evm/libraries/LibMinerRegistryOps.sol";
import "../evm/libraries/LibMinerBondOps.sol";
import "../evm/libraries/LibCanonicalIntentOps.sol";
import "../evm/libraries/LibEntityRegistryOps.sol";
import "../evm/libraries/LibEntityAdminOps.sol";
import "../evm/libraries/LibEntityBondOps.sol";
import "../evm/libraries/LibSettlementConfigOps.sol";
import "../evm/libraries/LibValidatorSetOps.sol";
import "../evm/libraries/LibValidatorHandoffOps.sol";
import "../evm/libraries/LibEntitlementPublishOps.sol";
import "../evm/libraries/LibMigrationOps.sol";
import "../evm/libraries/LibLedger.sol";
import "../evm/libraries/LibLedgerOps.sol";
import "../evm/libraries/LibLedgerActivationOps.sol";
import "../evm/libraries/LibLedgerUserOps.sol";
import "../evm/libraries/LibParamsOps.sol";
import "../evm/libraries/LibJobOps.sol";
import "../evm/libraries/LibJobSettleOps.sol";
import "../evm/libraries/LibSettlementOps.sol";
import "../evm/facets/JobFacet.sol";
import "../evm/facets/LedgerFacet.sol";

/// The linked libraries that hold facet code emit their events from the
/// diamond (delegatecall), so each re-declares the facet's event. The node,
/// the explorer and the indexer filter logs by topic0, so a re-declaration that
/// drifts by one type or parameter would make them silently miss every such
/// log. Every pair must hash the same.
contract LinkedLibraryEventsTest is Test {
    function test_minerRegistryEvents() public pure {
        assertEq(MinerRegistryFacet.MinerRegistered.selector, LibMinerRegistryOps.MinerRegistered.selector);
        assertEq(MinerRegistryFacet.MinerDeregistered.selector, LibMinerRegistryOps.MinerDeregistered.selector);
        assertEq(MinerRegistryFacet.MinerUpdated.selector, LibMinerRegistryOps.MinerUpdated.selector);
        assertEq(MinerRegistryFacet.MinerRequalified.selector, LibMinerRegistryOps.MinerRequalified.selector);
        assertEq(IIntentEvents.IntentRegistered.selector, LibMinerRegistryOps.IntentRegistered.selector);
        assertEq(MinerRegistryFacet.MinerBondSet.selector, LibMinerBondOps.MinerBondSet.selector);
        assertEq(MinerRegistryFacet.MinerBondReleased.selector, LibMinerBondOps.MinerBondReleased.selector);
        assertEq(MinerRegistryFacet.MinerBondWithdrawn.selector, LibMinerBondOps.MinerBondWithdrawn.selector);
        assertEq(MinerRegistryFacet.MinerBondParamsSet.selector, LibMinerBondOps.MinerBondParamsSet.selector);
        // MinerLifecycleFacet.reregisterMiner emits these through the same libraries.
        assertEq(MinerLifecycleFacet.MinerRegistered.selector, LibMinerRegistryOps.MinerRegistered.selector);
        assertEq(MinerLifecycleFacet.IntentRegistered.selector, LibMinerRegistryOps.IntentRegistered.selector);
        assertEq(MinerLifecycleFacet.MinerBondSet.selector, LibMinerBondOps.MinerBondSet.selector);
        assertEq(MinerLifecycleFacet.MinerBondReleased.selector, LibMinerBondOps.MinerBondReleased.selector);
        assertEq(MinerRegistryFacet.IntentAdded.selector, LibIntentLandingOps.IntentAdded.selector);
        assertEq(IntentCatalogFacet.IntentAdded.selector, LibIntentLandingOps.IntentAdded.selector);
        assertEq(MinerRegistryFacet.IntentRemoved.selector, LibCanonicalIntentOps.IntentRemoved.selector);
        assertEq(
            MinerRegistryFacet.RegistrationApproverSet.selector, LibCanonicalIntentOps.RegistrationApproverSet.selector
        );
        assertEq(MinerRegistryFacet.MigrationClosed.selector, LibMigrationOps.MigrationClosed.selector);
        // The intent catalog (LibIntentCatalog).
        assertEq(MinerRegistryFacet.PrefixAdded.selector, LibCanonicalIntentOps.PrefixAdded.selector);
        assertEq(MinerRegistryFacet.PrefixRemoved.selector, LibCanonicalIntentOps.PrefixRemoved.selector);
        assertEq(MinerRegistryFacet.IntentSpecSet.selector, LibIntentLandingOps.IntentSpecSet.selector);
        assertEq(IntentCatalogFacet.IntentSpecSet.selector, LibIntentLandingOps.IntentSpecSet.selector);
        assertEq(MinerRegistryFacet.IntentProposed.selector, LibIntentProposalOps.IntentProposed.selector);
        assertEq(IntentCatalogFacet.IntentProposed.selector, LibIntentProposalOps.IntentProposed.selector);
        assertEq(
            IntentCatalogFacet.IntentProposalResolved.selector, LibIntentProposalOps.IntentProposalResolved.selector
        );
        assertEq(
            IntentCatalogFacet.IntentProposalParamsSet.selector, LibIntentProposalOps.IntentProposalParamsSet.selector
        );
        assertEq(MinerRegistryFacet.MinerBondReleased.selector, LibIntentProposalOps.MinerBondReleased.selector);
        assertEq(IntentCatalogFacet.MinerBondReleased.selector, LibIntentProposalOps.MinerBondReleased.selector);
        assertEq(IntentCatalogFacet.IntentCreated.selector, LibIntentSpecOps.IntentCreated.selector);
        assertEq(IntentCatalogFacet.IntentVersioned.selector, LibIntentLandingOps.IntentVersioned.selector);
        assertEq(MinerRegistryFacet.MinerBondReleased.selector, LibCanonicalIntentOps.MinerBondReleased.selector);
        assertEq(MinerRegistryFacet.IntentRemoved.selector, LibIntentRemoval.IntentRemoved.selector);
        assertEq(IntentCatalogFacet.MinerBondReleased.selector, LibIntentRemoval.MinerBondReleased.selector);
        assertEq(IntentCatalogFacet.IntentSuspended.selector, LibIntentStatusOps.IntentSuspended.selector);
        assertEq(IntentCatalogFacet.IntentResumed.selector, LibIntentStatusOps.IntentResumed.selector);
        assertEq(
            IntentCatalogFacet.BootstrapEvaluatorApproved.selector,
            LibIntentStatusOps.BootstrapEvaluatorApproved.selector
        );
        assertEq(
            IntentCatalogFacet.BootstrapEvaluatorRevoked.selector, LibIntentStatusOps.BootstrapEvaluatorRevoked.selector
        );
    }

    function test_intentRegistryEvents() public pure {
        assertEq(IIntentEvents.IntentRegistered.selector, LibEntityRegistryOps.IntentRegistered.selector);
        assertEq(IIntentEvents.EntityDeregistered.selector, LibEntityRegistryOps.EntityDeregistered.selector);
        assertEq(IIntentEvents.WasmRegistered.selector, LibEntityRegistryOps.WasmRegistered.selector);
        assertEq(IntentRegistryFacet.EntityBondPosted.selector, LibEntityRegistryOps.EntityBondPosted.selector);
        assertEq(IntentRegistryFacet.EntityBondReleased.selector, LibEntityRegistryOps.EntityBondReleased.selector);
        assertEq(IIntentEvents.IntentRegistered.selector, LibEntityAdminOps.IntentRegistered.selector);
        assertEq(IIntentEvents.BackupWasmRegistered.selector, LibEntityAdminOps.BackupWasmRegistered.selector);
        assertEq(IntentRegistryFacet.EntityBondPosted.selector, LibEntityBondOps.EntityBondPosted.selector);
        assertEq(IntentRegistryFacet.EntityBondReleased.selector, LibEntityBondOps.EntityBondReleased.selector);
        assertEq(IntentRegistryFacet.EntityBondsSet.selector, LibEntityBondOps.EntityBondsSet.selector);
    }

    function test_adminEvents() public pure {
        assertEq(AdminFacet.DiamondCut.selector, LibDiamond.DiamondCut.selector);
    }

    function test_settlementEvents() public pure {
        assertEq(SettlementFacet.MinerPayoutAddressSet.selector, LibSettlementConfigOps.MinerPayoutAddressSet.selector);
        assertEq(SettlementFacet.SettlementOracleSet.selector, LibSettlementConfigOps.SettlementOracleSet.selector);
        assertEq(SettlementFacet.PausedSet.selector, LibSettlementConfigOps.PausedSet.selector);
    }

    function test_validatorRegistryEvents() public pure {
        assertEq(ValidatorRegistryFacet.ValidatorRegistered.selector, LibValidatorSetOps.ValidatorRegistered.selector);
        assertEq(ValidatorRegistryFacet.ValidatorEvicted.selector, LibValidatorSetOps.ValidatorEvicted.selector);
        assertEq(
            ValidatorRegistryFacet.ManagerHandoffProposed.selector,
            LibValidatorHandoffOps.ManagerHandoffProposed.selector
        );
        assertEq(ValidatorRegistryFacet.ManagerHandedOff.selector, LibValidatorHandoffOps.ManagerHandedOff.selector);
    }

    function test_ledgerEvents() public pure {
        assertEq(LedgerFacet.Deposited.selector, LibLedger.Deposited.selector);
        assertEq(LedgerFacet.WithdrawExecuted.selector, LibLedgerUserOps.WithdrawExecuted.selector);
        assertEq(LedgerFacet.WithdrawShortPaid.selector, LibLedgerUserOps.WithdrawShortPaid.selector);
        assertEq(LedgerFacet.LedgerRootAccepted.selector, LibLedgerOps.LedgerRootAccepted.selector);
        assertEq(LedgerFacet.LedgerRootActivated.selector, LibLedgerActivationOps.LedgerRootActivated.selector);
        assertEq(
            LedgerFacet.LedgerRootActivationFailed.selector, LibLedgerActivationOps.LedgerRootActivationFailed.selector
        );
        assertEq(
            EntitlementFacet.EntitlementRootsVetoedThrough.selector, LibLedger.EntitlementRootsVetoedThrough.selector
        );
        assertEq(SettlementFacet.PausedSet.selector, LibLedger.PausedSet.selector);
    }

    function test_paramsAndJobEvents() public pure {
        assertEq(AdminFacet.ProtocolParamsSet.selector, LibParamsOps.ProtocolParamsSet.selector);
        assertEq(IERC8183Job.JobCreated.selector, LibJobOps.JobCreated.selector);
        assertEq(IERC8183Job.JobCancelled.selector, LibJobOps.JobCancelled.selector);
        assertEq(IERC8183Job.JobFailed.selector, LibJobOps.JobFailed.selector);
        assertEq(JobFacet.JobCallbackFailed.selector, LibJobOps.JobCallbackFailed.selector);
        assertEq(IERC8183Job.JobTerminal.selector, LibJobSettleOps.JobTerminal.selector);
        assertEq(IERC8183Job.JobOutput.selector, LibJobSettleOps.JobOutput.selector);
        assertEq(JobFacet.JobCallbackFailed.selector, LibJobSettleOps.JobCallbackFailed.selector);
    }

    function test_epochSettlementEvents() public pure {
        assertEq(SettlementFacet.EpochBlockChained.selector, LibSettlementOps.EpochBlockChained.selector);
        assertEq(SettlementFacet.EpochSubmitted.selector, LibSettlementOps.EpochSubmitted.selector);
    }

    function test_entitlementEvents() public pure {
        assertEq(
            EntitlementFacet.EntitlementRootsPublished.selector,
            LibEntitlementPublishOps.EntitlementRootsPublished.selector
        );
        assertEq(
            EntitlementFacet.EntitlementRootsProposed.selector,
            LibEntitlementPublishOps.EntitlementRootsProposed.selector
        );
    }

    /// Equal selectors do not mean equal logs: `indexed` changes the topics
    /// and data but not topic0. Emit both declarations and compare layouts.
    function _sameLayout(string memory name) internal {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 2, name);
        assertEq(logs[0].topics.length, logs[1].topics.length, string.concat(name, ": topics"));
        assertEq(logs[0].data.length, logs[1].data.length, string.concat(name, ": data"));
    }

    function test_epochSettlementEventLayouts() public {
        vm.recordLogs();
        emit SettlementFacet.EpochBlockChained(1, bytes32(uint256(2)), bytes32(uint256(3)), 4);
        emit LibSettlementOps.EpochBlockChained(1, bytes32(uint256(2)), bytes32(uint256(3)), 4);
        _sameLayout("EpochBlockChained");
        vm.recordLogs();
        emit SettlementFacet.EpochSubmitted(1, bytes32(uint256(2)), 3, 4);
        emit LibSettlementOps.EpochSubmitted(1, bytes32(uint256(2)), 3, 4);
        _sameLayout("EpochSubmitted");
        vm.recordLogs();
        emit LedgerFacet.Deposited(address(1), 2);
        emit LibLedger.Deposited(address(1), 2);
        _sameLayout("Deposited");
        vm.recordLogs();
        emit LedgerFacet.LedgerRootAccepted(1, 2, bytes32(uint256(3)), 4, 5, 6, 7, 8, 9);
        emit LibLedgerOps.LedgerRootAccepted(1, 2, bytes32(uint256(3)), 4, 5, 6, 7, 8, 9);
        _sameLayout("LedgerRootAccepted");
        vm.recordLogs();
        emit LedgerFacet.LedgerRootActivated(1, 2, 3, 4, 5);
        emit LibLedgerActivationOps.LedgerRootActivated(1, 2, 3, 4, 5);
        _sameLayout("LedgerRootActivated");
        vm.recordLogs();
        emit LedgerFacet.LedgerRootActivationFailed(1, 2, 3);
        emit LibLedgerActivationOps.LedgerRootActivationFailed(1, 2, 3);
        _sameLayout("LedgerRootActivationFailed");
    }
}
