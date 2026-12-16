// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./PrivilegedRoles.t.sol";

contract DeployValuesHarness is ProdDiamondBuilder {
    function protocolParams_() external view returns (LibParams.Params memory) {
        return _protocolParams();
    }

    /// A DeployProd diamond this harness owns, with the launch values set.
    function deployWithValues(bool testChain) external returns (address d) {
        d = this.build(address(this));
        IDiamondCut(d).diamondCut(this.pricingCut(), address(0), "");
        _setValues(d, testChain);
    }
}

/// The launch values DeployProd sets, from env with defaults. Every env
/// change is in one test: vm.setEnv is process-wide and tests run in parallel.
contract DeployProdValuesTest is Test {
    function test_launchValuesComeFromEnvWithDefaults() public {
        DeployValuesHarness h = new DeployValuesHarness();

        // A test chain: charge limit and cap, spacing, veto window and refund stay off.
        address d = h.deployWithValues(true);
        assertEq(LedgerFacet(d).chargeLimitOf(address(1)), 0);
        (,,,, uint256 cap) = LedgerFacet(d).ledgerTotals();
        assertEq(cap, 0);
        assertEq(SettlementFacet(d).minBlockSpacing(), 0);
        assertEq(WalletFacet(payable(d)).gasRefundMaxPrice(), 0);
        assertEq(AdminFacet(d).protocolParams().jobCallbackGas, 500_000);

        // A live chain without its money values is refused (audit A-06): no silent default.
        vm.expectRevert(bytes("live chain: set JOB_BASE_PRICE_USDC"));
        h.deployWithValues(false);
        vm.setEnv("JOB_BASE_PRICE_USDC", "1000000");
        vm.expectRevert(bytes("live chain: set AGENT_CHARGE_LIMIT_USDC"));
        h.deployWithValues(false);
        vm.setEnv("AGENT_CHARGE_LIMIT_USDC", "1000000000");
        vm.setEnv("LEDGER_CHARGE_CAP_USDC", "5000000000");
        vm.expectRevert(bytes("live chain: set GAS_REFUND_MAX_PRICE_WEI"));
        h.deployWithValues(false);
        vm.setEnv("GAS_REFUND_MAX_PRICE_WEI", "50000000000");

        // A live chain given beta 3's money values; the rest default: 500k callback gas, 4 h spacing, 6 h veto window.
        d = h.deployWithValues(false);
        assertEq(JobFacet(d).getJobBasePrice(), 1e6, "job price");
        LibParams.Params memory p = AdminFacet(d).protocolParams();
        assertEq(p.jobCallbackGas, 500_000, "callback gas");
        assertEq(p.withdrawBlocks, 2);
        assertEq(p.unbondPeriod, 21 days);
        assertEq(p.validatorBps, 2000);
        LibMinerBond.Params memory b = MinerRegistryFacet(d).minerBondParams();
        assertEq(b.baseUsd, 1e6);
        assertEq(b.additionalUsd, 1e5);
        assertEq(b.bulkUsd, 7e4);
        assertEq(b.fullPriceIntents, 9);
        assertEq(b.releaseDelay, 2 days);
        (uint64 adapterUsd, uint64 contributorUsd,,) = IntentRegistryFacet(d).entityBonds();
        assertEq(adapterUsd, 1e5);
        assertEq(contributorUsd, 1e6);
        (uint64 proposalUsd, bool keep) = IntentCatalogFacet(d).intentProposalParams();
        assertEq(proposalUsd, 1e6);
        assertFalse(keep);
        assertEq(IntentCatalogFacet(d).registerIntentUsd(), 1e6);
        (uint256[4] memory th, uint256[4] memory mul) = PricingFacet(d).getDemandTiers();
        assertEq(th[3], 1_000_000);
        assertEq(mul[0], 15_000);
        assertEq(mul[3], 100_000);
        assertEq(LedgerFacet(d).chargeLimitOf(address(1)), 1_000e6, "charge limit");
        (,,,, cap) = LedgerFacet(d).ledgerTotals();
        assertEq(cap, 5_000e6, "charge cap");
        assertEq(SettlementFacet(d).minBlockSpacing(), 4 hours);
        (,,, uint64 delay) = EntitlementFacet(d).entitlementProposal(0);
        assertEq(delay, 6 hours);
        assertEq(WalletFacet(payable(d)).gasRefundMaxPrice(), 50 gwei, "refund price");
        assertEq(WalletFacet(payable(d)).gasRefundOverhead(), 36_000);

        // Env overrides each.
        vm.setEnv("JOB_CALLBACK_GAS", "800000");
        vm.setEnv("MINER_BOND_USDC", "2000000");
        vm.setEnv("DEMAND_TIER_MULTIPLIERS_BPS", "12000,20000,40000,90000");
        vm.setEnv("LEDGER_CHARGE_CAP_USDC", "7000000000");
        vm.setEnv("GAS_REFUND_MAX_PRICE_WEI", "150000000000");
        vm.setEnv("EVALUATOR_BPS", "3500");
        d = h.deployWithValues(false);
        assertEq(AdminFacet(d).protocolParams().jobCallbackGas, 800_000, "JOB_CALLBACK_GAS");
        assertEq(MinerRegistryFacet(d).minerBondParams().baseUsd, 2e6, "MINER_BOND_USDC");
        (, mul) = PricingFacet(d).getDemandTiers();
        assertEq(mul[3], 90_000, "DEMAND_TIER_MULTIPLIERS_BPS");
        (,,,, cap) = LedgerFacet(d).ledgerTotals();
        assertEq(cap, 7_000e6, "LEDGER_CHARGE_CAP_USDC");
        assertEq(WalletFacet(payable(d)).gasRefundMaxPrice(), 150 gwei, "GAS_REFUND_MAX_PRICE_WEI");
        assertEq(AdminFacet(d).protocolParams().evaluatorBps, 3500, "EVALUATOR_BPS");

        // Refused: a value a cast would wrap, a wrong tier count, a live cap of 0.
        vm.setEnv("JOB_CALLBACK_GAS", "4294967296");
        vm.expectRevert(bytes("JOB_CALLBACK_GAS is too large"));
        h.protocolParams_();
        vm.setEnv("JOB_CALLBACK_GAS", "500000");
        vm.setEnv("DEMAND_TIER_MULTIPLIERS_BPS", "12000,20000,40000");
        vm.expectRevert(bytes("DEMAND_TIER_MULTIPLIERS_BPS needs 4 values"));
        h.deployWithValues(false);
        vm.setEnv("DEMAND_TIER_MULTIPLIERS_BPS", "15000,25000,50000,100000");
        vm.setEnv("LEDGER_CHARGE_CAP_USDC", "0");
        vm.expectRevert(bytes("live chain: the charge limit and cap must not be 0"));
        h.deployWithValues(false);
        vm.setEnv("LEDGER_CHARGE_CAP_USDC", "5000000000");
        vm.setEnv("EVALUATOR_BPS", "4000");
    }
}
