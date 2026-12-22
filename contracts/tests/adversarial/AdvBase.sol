// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "../../script/DeployProd.s.sol";
import "../../evm/libraries/GenesisIntents.sol";
import "../../evm/test/SimpleERC20.sol";

/// DeployProd's facets and cut, owned by `owner_` (as PrivilegedRoles.t.sol).
contract AdvProdBuilder is DeployProd {
    function build(address owner_) external returns (address) {
        bytes memory init = abi.encodeWithSelector(
            AdminFacet.initializeDiamond.selector, "Ethereum", 1, "Telegraph", "MSG", address(0), 0
        );
        return _deployDiamond(_deployFacetsAndBuildCuts(), owner_, init);
    }

    function pricingCut() external returns (IDiamondCut.FacetCut[] memory c) {
        c = new IDiamondCut.FacetCut[](1);
        c[0] = _toCut(address(new PricingFacet()), getPricingSelectors());
    }
}

/// A mainnet-shaped diamond (chainid 1, so no test-chain relaxations), set up
/// the way DeployProd.run() does. Only outside roles act in the attacks.
abstract contract AdvBase is Test {
    uint256 internal constant USDC = 1e6;
    address internal owner = address(0x0A11CE);
    address internal node = address(0x40DE); // settlement + volume oracle
    address internal guardian = address(0x6A2D);
    address payable internal treasury = payable(address(0x7EA5));
    address internal attacker = address(0xBAD);
    address internal victim = address(0x71C7);
    address internal diamond;
    SimpleERC20 internal usdc;

    function setUp() public virtual {
        vm.chainId(1);
        vm.warp(1_800_000_000);
        AdvProdBuilder b = new AdvProdBuilder();
        diamond = b.build(owner);
        IDiamondCut.FacetCut[] memory c = b.pricingCut();
        usdc = new SimpleERC20("USD Coin", "USDC", 6);

        vm.startPrank(owner);
        IDiamondCut(diamond).diamondCut(c, address(0), "");
        LedgerFacet(diamond).setUSDCToken(address(usdc));
        TreasuryFacet(diamond).setTreasury(treasury);
        JobFacet(diamond).setJobBasePrice(1 * USDC);
        MinerRegistryFacet(diamond).setMinerBondParams(
            LibMinerBond.Params({
                baseUsd: 1_000_000, additionalUsd: 100_000, bulkUsd: 70_000, fullPriceIntents: 9, releaseDelay: 2 days
            })
        );
        IntentRegistryFacet(diamond).setEntityBonds(100_000, 1_000_000);
        IntentCatalogFacet(diamond).setIntentProposalParams(1_000_000, false);
        IntentCatalogFacet(diamond).setRegisterIntentUsd(1_000_000);
        uint256[4] memory thresholds = [uint256(1000), 10000, 100000, 1000000];
        uint256[4] memory multipliers = [uint256(15000), 25000, 50000, 100000];
        PricingFacet(diamond).setDemandTiers(thresholds, multipliers);
        LedgerFacet(diamond).setDefaultChargeLimit(100 * USDC);
        LedgerFacet(diamond).setLedgerChargeCap(10_000 * USDC);
        LedgerFacet(diamond).setLedgerGuardian(guardian);
        SettlementFacet(diamond).setSettlementOracle(node);
        SettlementFacet(diamond).setMinBlockSpacing(4 hours);
        EntitlementFacet(diamond).setEntitlementActivationDelay(6 hours);
        PricingFacet(diamond).setVolumeOracle(node);
        ValidatorRegistryFacet(diamond).setBLSBypass(true, true);
        _seedPrefixes();
        MinerRegistryFacet(diamond).closeMigration();
        vm.stopPrank();
        // Every root attested here; RootAttest.t.sol tests the attestation rule.
        vm.store(diamond, LibRootAttest.POSITION, bytes32(uint256(type(uint64).max)));
    }

    function _seedPrefixes() internal {
        string[] memory all = GenesisIntents.list();
        uint8[] memory kinds = GenesisIntents.kinds();
        for (uint256 start = 0; start < all.length; start += 12) {
            uint256 end = start + 12 > all.length ? all.length : start + 12;
            string[] memory n = new string[](end - start);
            uint8[] memory k = new uint8[](end - start);
            for (uint256 i = start; i < end; i++) {
                n[i - start] = all[i];
                k[i - start] = kinds[i];
            }
            MinerRegistryFacet(diamond).addPrefixes(n, k);
        }
    }

    /// A funded wallet that approved the diamond.
    function _fund(address who, uint256 amount) internal {
        usdc.transfer(who, amount);
        vm.prank(who);
        usdc.approve(diamond, type(uint256).max);
    }

    /// FX_NOW_EUR as script/intents/fx_now.json has it (response format shortened).
    function _fxEurSpec() internal pure returns (LibIntentCatalog.Spec memory s) {
        s.comparatorCode = 2;
        s.toleranceBps = 50;
        s.scale = 10000;
        s.questionKeys = new string[](1);
        s.questionKeys[0] = "EUR";
        s.questionTemplate = "What is the current USD/{key} mid-market exchange rate?";
        s.label = "FX_NOW_EUR mid-market rate";
        s.responseFormat = "{\"fields\":[]}";
        s.truthParams = "{}";
    }

    function _intents(string memory a) internal pure returns (string[] memory s) {
        s = new string[](1);
        s[0] = a;
    }
}
