// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Script.sol";
import "forge-std/console.sol";
import "@openzeppelin/contracts/access/manager/AccessManager.sol";
import "../evm/facets/AdminFacet.sol";
import "../evm/facets/EntitlementFacet.sol";
import "../evm/facets/EscrowBondFacet.sol";
import "../evm/facets/IntentCatalogFacet.sol";
import "../evm/facets/IntentRegistryFacet.sol";
import "../evm/facets/JobFacet.sol";
import "../evm/facets/LedgerFacet.sol";
import "../evm/facets/MinerRegistryFacet.sol";
import "../evm/facets/PricingFacet.sol";
import "../evm/facets/SettlementFacet.sol";
import "../evm/facets/TreasuryFacet.sol";
import "../evm/facets/ValidatorRegistryFacet.sol";
import "../evm/facets/WalletFacet.sol";
import "../evm/facets/WebSocketFacet.sol";
import "../evm/interfaces/diamond/IDiamondCut.sol";

/// @title SetupAccessManager
/// @notice Route C (Ahmad, 18 Dec): an OpenZeppelin AccessManager becomes the
/// diamond's owner and every owner function is given to one of four tiers.
///
///   Tier 1 Root       upgrades, ownership, role keys, bounds; 48 h, cancellable
///   Tier 2 Economics  economic values within the bounds; the only unpause
///   Tier 3 Emergency  pause, veto; no unpause, spend or upgrade
///   Tier 4 Catalog    catalog, collectors
///   Tier 5 (approval key)  only signs registration approvals; no role
///
/// Tier 1 also holds the manager's own ADMIN_ROLE with the same delay, so every
/// permission change waits 48 h too, and the canceller can cancel those as well
/// (the manager's admin selectors map to ROOT only for cancel's guardian lookup;
/// who may call them stays the admin). The deployer must be the diamond owner
/// and keeps no role.
///
///   DIAMOND_ADDRESS, PRIVATE_KEY (the owner), TIER1_ROOT, TIER1_CANCELLER,
///   TIER2_ECON, TIER3_EMERGENCY (comma list), TIER4_CATALOG,
///   TIER1_DELAY_SECONDS (default 48 h)
contract SetupAccessManager is Script {
    uint64 internal constant ROOT = 1;
    uint64 internal constant ECON = 2;
    uint64 internal constant EMERGENCY = 3;
    uint64 internal constant CATALOG = 4;
    uint64 internal constant CANCELLER = 5;
    // Base mainnet: id 5 is left free for the Tier 5 approval key, which holds no role.
    uint64 internal constant CANCELLER_MAINNET = 6;

    struct Holders {
        address root;
        address canceller;
        address econ;
        address[] emergency;
        address catalog;
        uint32 rootDelay;
    }

    function run() external returns (address) {
        address diamond = vm.envAddress("DIAMOND_ADDRESS");
        uint256 pk = vm.envUint("PRIVATE_KEY");
        Holders memory h = Holders({
            root: vm.envAddress("TIER1_ROOT"),
            canceller: vm.envAddress("TIER1_CANCELLER"),
            econ: vm.envAddress("TIER2_ECON"),
            emergency: vm.envAddress("TIER3_EMERGENCY", ","),
            catalog: vm.envAddress("TIER4_CATALOG"),
            rootDelay: uint32(vm.envOr("TIER1_DELAY_SECONDS", uint256(48 hours)))
        });
        vm.startBroadcast(pk);
        AccessManager m = setup(diamond, h, vm.addr(pk));
        vm.stopBroadcast();
        console.log("AccessManager (diamond owner):", address(m));
        return address(m);
    }

    /// Run by `deployer`, the diamond's owner.
    function setup(address diamond, Holders memory h, address deployer) internal returns (AccessManager m) {
        require(h.root != address(0) && h.canceller != address(0) && h.econ != address(0), "zero holder");
        require(h.catalog != address(0) && h.emergency.length > 0, "zero holder");
        require(h.root != h.canceller, "the canceller must be a separate address");
        require(h.rootDelay >= 48 hours || block.chainid == 31337, "tier 1 delay under 48 h");
        m = new AccessManager(deployer);
        uint64 cancellerRole = block.chainid == 8453 ? CANCELLER_MAINNET : CANCELLER;

        // Ownership first, while acceptOwnership is still the deployer's (ADMIN, no delay).
        AdminFacet(diamond).transferOwnership(address(m));
        m.execute(diamond, abi.encodeCall(AdminFacet.acceptOwnership, ()));
        require(AdminFacet(diamond).owner() == address(m), "handover failed");

        m.setTargetFunctionRole(diamond, tier1(), ROOT);
        m.setTargetFunctionRole(diamond, tier2(), ECON);
        m.setTargetFunctionRole(diamond, tier3(), EMERGENCY);
        m.setTargetFunctionRole(diamond, tier4(), CATALOG);
        m.setTargetFunctionRole(address(m), managerAdmin(), ROOT);
        m.setRoleGuardian(ROOT, cancellerRole);
        m.setTargetAdminDelay(diamond, h.rootDelay); // takes effect after minSetback (5 days)
        m.labelRole(ROOT, "TIER1_ROOT");
        m.labelRole(ECON, "TIER2_ECON");
        m.labelRole(EMERGENCY, "TIER3_EMERGENCY");
        m.labelRole(CATALOG, "TIER4_CATALOG");
        m.labelRole(cancellerRole, "TIER1_CANCELLER");

        m.grantRole(ROOT, h.root, h.rootDelay);
        m.grantRole(cancellerRole, h.canceller, 0);
        m.grantRole(ECON, h.econ, 0);
        for (uint256 i = 0; i < h.emergency.length; i++) {
            m.grantRole(EMERGENCY, h.emergency[i], 0);
        }
        m.grantRole(CATALOG, h.catalog, 0);

        m.grantRole(m.ADMIN_ROLE(), h.root, h.rootDelay);
        m.renounceRole(m.ADMIN_ROLE(), deployer);
    }

    // ── The tiers ────────────────────────────────────────────────────────────
    // Every owner-gated function a DeployProd diamond routes, and the owner's
    // collector revocation (deregisterEntity; registrants call it directly).

    function tier1() internal pure returns (bytes4[] memory s) {
        s = new bytes4[](19);
        s[0] = IDiamondCut.diamondCut.selector;
        s[1] = AdminFacet.transferOwnership.selector;
        s[2] = AdminFacet.acceptOwnership.selector;
        s[3] = AdminFacet.setParamBounds.selector;
        s[4] = TreasuryFacet.setTreasury.selector;
        s[5] = TreasuryFacet.emergencyWithdraw.selector;
        s[6] = TreasuryFacet.emergencyWithdrawNative.selector;
        s[7] = TreasuryFacet.rescueERC20.selector;
        s[8] = LedgerFacet.setUSDCToken.selector;
        s[9] = SettlementFacet.setSettlementOracle.selector;
        s[10] = PricingFacet.setVolumeOracle.selector;
        s[11] = EscrowBondFacet.setBondAttester.selector;
        s[12] = LedgerFacet.setLedgerGuardian.selector;
        s[13] = MinerRegistryFacet.setRegistrationApprover.selector;
        s[14] = ValidatorRegistryFacet.setBLSBypass.selector;
        s[15] = ValidatorRegistryFacet.setValidatorRegistrationOpen.selector;
        s[16] = ValidatorRegistryFacet.approveValidatorSeat.selector;
        // The stake/rescue token (AUD-18) and the subsidy pool's ETH.
        s[17] = AdminFacet.setMachina.selector;
        s[18] = WalletFacet.reimburseFromSubsidy.selector;
    }

    function tier2() internal pure returns (bytes4[] memory s) {
        s = new bytes4[](18);
        s[0] = AdminFacet.setProtocolParams.selector;
        s[1] = JobFacet.setJobBasePrice.selector;
        s[17] = JobFacet.setCallbackFee.selector;
        s[2] = PricingFacet.setDemandTiers.selector;
        s[3] = MinerRegistryFacet.setMinerBondParams.selector;
        s[4] = IntentRegistryFacet.setEntityBonds.selector;
        s[5] = IntentCatalogFacet.setRegisterIntentUsd.selector;
        s[6] = IntentCatalogFacet.setIntentProposalParams.selector;
        s[7] = WalletFacet.setGasRefundMaxPrice.selector;
        s[8] = WalletFacet.setGasRefundOverhead.selector;
        s[9] = LedgerFacet.setLedgerChargeCap.selector;
        s[10] = LedgerFacet.setDefaultChargeLimit.selector;
        s[11] = EntitlementFacet.setEntitlementActivationDelay.selector;
        s[12] = SettlementFacet.setMinBlockSpacing.selector;
        // Undoing a brake is tier 2's, after review.
        s[13] = SettlementFacet.unpause.selector;
        s[14] = EntitlementFacet.approveRootsThrough.selector;
        s[15] = IntentCatalogFacet.resumeIntent.selector;
        s[16] = WebSocketFacet.unblacklistWallet.selector;
    }

    function tier3() internal pure returns (bytes4[] memory s) {
        s = new bytes4[](7);
        s[6] = MinerRegistryFacet.disableRegistrationApprovals.selector;
        s[0] = SettlementFacet.pause.selector;
        s[1] = EntitlementFacet.vetoEntitlementRoots.selector;
        s[2] = EntitlementFacet.vetoEntitlementRootsThrough.selector;
        s[3] = IntentCatalogFacet.suspendIntent.selector;
        s[4] = WebSocketFacet.blacklistWallet.selector;
        s[5] = ValidatorRegistryFacet.recomputeActiveSet.selector;
    }

    function tier4() internal pure returns (bytes4[] memory s) {
        s = new bytes4[](22);
        s[0] = IntentCatalogFacet.addIntent.selector;
        s[1] = IntentCatalogFacet.addIntents.selector;
        s[2] = IntentCatalogFacet.indexIntents.selector;
        s[3] = IntentCatalogFacet.approveIntent.selector;
        s[4] = IntentCatalogFacet.rejectIntent.selector;
        s[5] = IntentCatalogFacet.approveBootstrapEvaluator.selector;
        s[6] = IntentCatalogFacet.revokeBootstrapEvaluator.selector;
        s[7] = IntentRegistryFacet.registerCollector.selector;
        s[8] = IntentRegistryFacet.deregisterEntity.selector;
        s[9] = IntentRegistryFacet.registerBackupWasm.selector;
        s[10] = MinerRegistryFacet.addPrefix.selector;
        s[11] = MinerRegistryFacet.addPrefixes.selector;
        s[12] = MinerRegistryFacet.removePrefix.selector;
        s[13] = MinerRegistryFacet.importMiners.selector;
        s[14] = MinerRegistryFacet.closeMigration.selector;
        s[15] = AdminFacet.setEntryFees.selector;
        s[16] = AdminFacet.setStartChain.selector;
        s[17] = AdminFacet.setChainType.selector;
        s[18] = AdminFacet.setDistributionContract.selector;
        s[19] = AdminFacet.setPriceMapping.selector;
        // Destructive catalog edits, not brakes (setIntentKinds deletes specs).
        s[20] = MinerRegistryFacet.removeIntent.selector;
        s[21] = MinerRegistryFacet.setIntentKinds.selector;
    }

    /// The manager's own admin functions: mapped to ROOT so ROOT's guardian
    /// (the canceller) may cancel them once scheduled.
    function managerAdmin() internal pure returns (bytes4[] memory s) {
        s = new bytes4[](10);
        s[0] = AccessManager.labelRole.selector;
        s[1] = AccessManager.grantRole.selector;
        s[2] = AccessManager.revokeRole.selector;
        s[3] = AccessManager.setRoleAdmin.selector;
        s[4] = AccessManager.setRoleGuardian.selector;
        s[5] = AccessManager.setGrantDelay.selector;
        s[6] = AccessManager.setTargetFunctionRole.selector;
        s[7] = AccessManager.setTargetAdminDelay.selector;
        s[8] = AccessManager.setTargetClosed.selector;
        s[9] = AccessManager.updateAuthority.selector;
    }
}
