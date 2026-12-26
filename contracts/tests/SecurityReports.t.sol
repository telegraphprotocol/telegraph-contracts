// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "./FlywheelFixture.sol";
import "../evm/facets/PricingFacet.sol";
import "../evm/facets/SettlementFacet.sol";
import "../evm/facets/WalletFacet.sol";
import "../evm/facets/IntentCatalogFacet.sol";
import "../evm/facets/MinerRegistryFacet.sol";
import "../evm/facets/JobFacet.sol";
import "../evm/interfaces/OnChainData.sol";
import "../evm/facets/TreasuryFacet.sol";
import "../evm/libraries/LibIntentCatalog.sol";
import "../evm/test/SimpleERC20.sol";
import "../evm/interfaces/diamond/IDiamondCut.sol";

/// Regression tests for the 23 Dec private security reports (telegraph-contracts
/// a1c5af2). One contract per finding; names carry the report id.

/// Calls setIntentVolumes twice in one transaction with different intent ids: the
/// shape a compromised oracle used to stack refunds (F-01).
contract ReentrantOracle {
    PricingFacet immutable d;
    uint256 nonce;


    constructor(PricingFacet d_) {
        d = d_;
    }

    receive() external payable {}

    function attack(bytes32 id) external {
        bytes32[] memory ids = new bytes32[](1);
        uint256[] memory v = new uint256[](1);
        ids[0] = id;
        v[0] = 1;
        d.setIntentVolumes(ids, v);
        nonce++;
        ids[0] = bytes32(uint256(id) ^ nonce);
        d.setIntentVolumes(ids, v);
    }
}

contract SecurityReportsTest is FlywheelFixture {
    function _fundPool() internal {
        bytes4[] memory sel = new bytes4[](2);
        sel[0] = WalletFacet.setGasRefundMaxPrice.selector;
        sel[1] = WalletFacet.gasRefundMaxPrice.selector;
        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](1);
        cuts[0] = IDiamondCut.FacetCut(address(new WalletFacet()), IDiamondCut.FacetCutAction.Add, sel);
        IDiamondCut(diamond).diamondCut(cuts, address(0), "");
        WalletFacet(payable(diamond)).fundGasSubsidyPool{value: 1 ether}();
        vm.deal(keeper, 10 ether);
    }

    function _pool() internal view returns (uint256) {
        return WalletFacet(payable(diamond)).gasSubsidyPoolBalance();
    }

    /// F-01a: the volume push is a node-key money path — it stops when paused.
    function test_setIntentVolumes_revertsWhenPaused() public {
        _fundPool();
        PricingFacet(diamond).setVolumeOracle(keeper);
        SettlementFacet(diamond).pause();
        bytes32[] memory ids = new bytes32[](1);
        uint256[] memory v = new uint256[](1);
        ids[0] = bytes32("x");
        v[0] = 1;
        vm.prank(keeper);
        vm.expectRevert("paused");
        PricingFacet(diamond).setIntentVolumes(ids, v);
    }

    /// F-01b: an empty batch is refused (it paid the per-call overhead for nothing).
    function test_setIntentVolumes_revertsOnEmptyBatch() public {
        _fundPool();
        PricingFacet(diamond).setVolumeOracle(keeper);
        bytes32[] memory none = new bytes32[](0);
        uint256[] memory noneV = new uint256[](0);
        vm.prank(keeper);
        vm.expectRevert("empty batch");
        PricingFacet(diamond).setIntentVolumes(none, noneV);
    }

    /// F-01c: a contract oracle batching refunded calls in one transaction is paid
    /// nothing. Before the fix each call pocketed the per-call overhead again.
    function test_batchingOracleIsNotRefunded() public {
        _fundPool();
        ReentrantOracle oracle = new ReentrantOracle(PricingFacet(diamond));
        // Refund pays the settlement oracle; the volume gate checks the volume oracle.
        // In prod both are the node key — a compromised one holds both roles.
        PricingFacet(diamond).setVolumeOracle(address(oracle));
        SettlementFacet(diamond).setSettlementOracle(address(oracle));
        WalletFacet(payable(diamond)).setGasRefundMaxPrice(100 gwei);
        vm.cool(diamond);
        vm.txGasPrice(10 gwei);

        // Only code can make several calls in one transaction: it is paid nothing.
        uint256 before = _pool();
        oracle.attack(bytes32("b"));
        assertEq(_pool(), before, "a contract oracle is not refunded");
    }

    /// F-03: a forfeited proposal bond (keepBondOnReject) is the treasury's — it
    /// must land in protocolFeesOwed, not in unobligated free USDC.
    function test_rejectedBond_accruesToProtocolFees() public {
        // The fixture diamond has no catalog facet; cut in just the proposal surface.
        bytes4[] memory catSel = new bytes4[](3);
        catSel[0] = IntentCatalogFacet.setIntentProposalParams.selector;
        catSel[1] = IntentCatalogFacet.proposeIntent.selector;
        catSel[2] = IntentCatalogFacet.rejectIntent.selector;
        IDiamondCut.FacetCut[] memory catCuts = new IDiamondCut.FacetCut[](1);
        catCuts[0] = IDiamondCut.FacetCut(address(new IntentCatalogFacet()), IDiamondCut.FacetCutAction.Add, catSel);
        IDiamondCut(diamond).diamondCut(catCuts, address(0), "");
        bytes4[] memory regSel = new bytes4[](1);
        regSel[0] = MinerRegistryFacet.addPrefix.selector;
        IDiamondCut.FacetCut[] memory regCuts = new IDiamondCut.FacetCut[](1);
        regCuts[0] = IDiamondCut.FacetCut(address(new MinerRegistryFacet()), IDiamondCut.FacetCutAction.Add, regSel);
        IDiamondCut(diamond).diamondCut(regCuts, address(0), "");
        // A judgment-kind parent prefix, so the empty spec is valid for the proposal.
        MinerRegistryFacet(diamond).addPrefix("WEATHER_FORECAST_PROBE", 3);
        IntentCatalogFacet(diamond).setIntentProposalParams(1_000_000, true);
        address proposer = address(0x9001);
        usdc.mint(proposer, 1_000_000);
        vm.prank(proposer);
        usdc.approve(diamond, 1_000_000);
        LibIntentCatalog.Spec memory spec;
        vm.prank(proposer);
        IntentCatalogFacet(diamond).proposeIntent("WEATHER_FORECAST_PROBE_2026", "probe description for the bond accounting test", spec);
        assertEq(usdc.balanceOf(address(diamond)), 1_000_000, "the bond is held");

        uint256 owedBefore = TreasuryFacet(diamond).protocolFeesOwed();
        vm.prank(owner);
        IntentCatalogFacet(diamond).rejectIntent("WEATHER_FORECAST_PROBE_2026");
        assertEq(TreasuryFacet(diamond).protocolFeesOwed(), owedBefore + 1_000_000, "the forfeited bond is the treasury's");
    }


    /// F-04: jobs for suspended intents are refused at create, not after the
    /// agent's USDC is locked.
    function test_suspendedIntent_createJobReverts() public {
        bytes4[] memory sSel = new bytes4[](1);
        sSel[0] = IntentCatalogFacet.suspendIntent.selector;
        IDiamondCut.FacetCut[] memory sCuts = new IDiamondCut.FacetCut[](1);
        sCuts[0] = IDiamondCut.FacetCut(address(new IntentCatalogFacet()), IDiamondCut.FacetCutAction.Add, sSel);
        IDiamondCut(diamond).diamondCut(sCuts, address(0), "");

        usdc.mint(agent, 10e6);
        vm.prank(agent);
        usdc.approve(diamond, 10e6);
        IntentCatalogFacet(diamond).suspendIntent("WEATHER_CHECK");
        OnChainData memory empty;
        vm.prank(agent);
        vm.expectRevert("intent suspended");
        JobFacet(diamond).createJob(keccak256("WEATHER_CHECK"), empty, address(0));
    }

}
