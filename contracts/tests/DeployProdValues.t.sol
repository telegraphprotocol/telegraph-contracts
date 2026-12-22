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

    function seatAndAttester(address d, bool testChain, address oracle) external {
        _seatValidator(d, testChain);
        _bondAttester(d, testChain, oracle);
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

        // A live chain given the money values (decision 7, provisional); the rest default to Ahmad's 18 Dec values.
        d = h.deployWithValues(false);
        assertEq(JobFacet(d).getJobBasePrice(), 1e6, "job price");
        LibParams.Params memory p = AdminFacet(d).protocolParams();
        assertEq(p.jobCallbackGas, 500_000, "callback gas");
        assertEq(p.withdrawBlocks, 2);
        assertEq(p.unbondPeriod, 21 days);
        assertEq(p.validatorBps, 2000);
        assertEq(p.evaluatorBps, 4000);
        assertEq(p.adapterBps, 3750);
        assertEq(p.withdrawFallback, 7 days);
        assertEq(p.jobCancelDelay, 1 hours);
        assertEq(p.minerMinPriceUsdc, 1000, "miner floor 0.001");
        LibMinerBond.Params memory b = MinerRegistryFacet(d).minerBondParams();
        assertEq(b.baseUsd, 1e6);
        assertEq(b.additionalUsd, 1e5);
        assertEq(b.bulkUsd, 1e5, "no volume discount");
        assertEq(b.fullPriceIntents, 9);
        assertEq(b.releaseDelay, 2 days);
        (uint64 adapterUsd, uint64 contributorUsd,,) = IntentRegistryFacet(d).entityBonds();
        assertEq(adapterUsd, 1e6);
        assertEq(contributorUsd, 1e6);
        (uint64 proposalUsd, bool keep) = IntentCatalogFacet(d).intentProposalParams();
        assertEq(proposalUsd, 1e6);
        assertFalse(keep);
        assertEq(IntentCatalogFacet(d).registerIntentUsd(), 1e6);
        (uint256[4] memory th, uint256[4] memory mul) = PricingFacet(d).getDemandTiers();
        assertEq(th[3], 1_000_000);
        assertEq(mul[0], 10_000);
        assertEq(mul[3], 10_000);
        assertEq(LedgerFacet(d).chargeLimitOf(address(1)), 1_000e6, "charge limit");
        (,,,, cap) = LedgerFacet(d).ledgerTotals();
        assertEq(cap, 5_000e6, "charge cap");
        assertEq(SettlementFacet(d).minBlockSpacing(), 6 hours);
        (,,, uint64 delay) = EntitlementFacet(d).entitlementProposal(0);
        assertEq(delay, 12 hours);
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

        // Decision 2: no bypass on a live chain; the stake token and our validator's seat are required.
        address oracle = address(0x0AC1E);
        vm.setEnv("GENESIS_BLS_BYPASS", "true");
        vm.expectRevert(bytes("live chain: no BLS bypass (decision 2); seat the validator instead"));
        h.seatAndAttester(d, false, oracle);
        vm.setEnv("GENESIS_BLS_BYPASS", "false");
        vm.expectRevert(bytes("live chain: set VALIDATOR_STAKE_TOKEN and VALIDATOR_MANAGER"));
        h.seatAndAttester(d, false, oracle);
        address stake = address(new SimpleERC20("Stake", "STK", 6));
        vm.setEnv("VALIDATOR_STAKE_TOKEN", vm.toString(stake));
        vm.setEnv("VALIDATOR_MANAGER", vm.toString(address(0xAAA1)));
        h.seatAndAttester(d, false, oracle);
        assertTrue(ValidatorRegistryFacet(d).validatorSeatApproved(address(0xAAA1)), "seat approved");
        assertEq(ViewFacet(d).machinaToken(), stake, "stake token");
        (bool epochBypass, bool jobBypass) = ValidatorRegistryFacet(d).blsBypass();
        assertFalse(epochBypass || jobBypass, "BLS on");
        // Decisions 9/16: the bond attester defaults to the settlement key live.
        assertEq(address(uint160(uint256(vm.load(d, keccak256("telegraph.escrowbond.v1"))))), oracle, "bond attester");
        vm.setEnv("VALIDATOR_STAKE_TOKEN", vm.toString(address(0)));
        vm.setEnv("VALIDATOR_MANAGER", vm.toString(address(0)));
    }
}
