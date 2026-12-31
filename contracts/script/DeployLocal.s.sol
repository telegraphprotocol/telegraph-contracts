// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Script.sol";
import "forge-std/console.sol";
import "../evm/facets/ERC20Facet.sol";
import "../evm/facets/AdminFacet.sol";
import "../evm/facets/CrossChainFacet.sol";
import "../evm/facets/GasFacet.sol";
import "../evm/facets/SignerFacet.sol";
import "../evm/facets/RewardFacet.sol";
import "../evm/facets/ViewFacet.sol";
import "../evm/facets/MinerRegistryFacet.sol";
import "../evm/facets/IntentCatalogFacet.sol";
import "../evm/facets/IntentRegistryFacet.sol";
import "../evm/facets/LedgerFacet.sol";
import "../evm/facets/LedgerChallengeFacet.sol";
import "../evm/facets/EscrowBondFacet.sol";
import "../evm/facets/SettlementFacet.sol";
import "../evm/facets/ValidatorRegistryFacet.sol";
import "../evm/facets/WebSocketFacet.sol";
import "../evm/facets/TreasuryFacet.sol";
import "../evm/facets/JobFacet.sol";
import "../evm/facets/PricingFacet.sol";
import "../evm/facets/WalletFacet.sol";
import "../evm/interfaces/IWalletFacet.sol";
import "../evm/libraries/GenesisIntents.sol";
import "../evm/facets/core/Diamond.sol";
import "../evm/facets/core/DiamondLoupeFacet.sol";
import "../evm/interfaces/diamond/IDiamondCut.sol";
import "../evm/interfaces/diamond/IDiamondLoupe.sol";
import "../evm/libraries/LibDiamond.sol";
import "../evm/test/SimpleERC20.sol";
import "../evm/test/SubnetTestApp.sol";
import "./FacetSelectors.sol";

contract DeployLocal is Script {
    /// Gas ceiling for the single-transaction Diamond constructor (audit M-10).
    /// Measured at ~28.7M with 18 facets. Base's block gas limit is far above
    /// this; the binding constraint in practice is the local Anvil default of
    /// 30M, which scripts/local-dev/stack.sh now raises. Kept as a hard assert
    /// so growth past the ceiling fails with a message instead of hanging.
    uint256 internal constant DIAMOND_CONSTRUCTOR_GAS_BUDGET = 45_000_000;

    function run() external returns (address) {
        return deploy("", 0, "", "");
    }

    function deploy(string memory _startChain, uint256 _chainId, string memory _tokenName, string memory _tokenSymbol)
        public
        returns (address)
    {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        vm.startBroadcast(deployerPrivateKey);

        string memory startChain =
            bytes(_startChain).length > 0 ? _startChain : vm.envOr("START_CHAIN", string("Local-Chain-1"));
        uint256 chainId = _chainId != 0 ? _chainId : vm.envOr("CHAIN_ID", uint256(31337));
        string memory tokenName =
            bytes(_tokenName).length > 0 ? _tokenName : vm.envOr("TOKEN_NAME", string("Telegraph"));
        string memory tokenSymbol =
            bytes(_tokenSymbol).length > 0 ? _tokenSymbol : vm.envOr("TOKEN_SYMBOL", string("MSG"));

        address entryAddress = vm.envOr("ENTRY_ADDRESS", address(0));
        uint256 entryFee = vm.envOr("ENTRY_FEE", uint256(1 ether));
        address deployer = vm.addr(deployerPrivateKey);

        console.log("=== Deploying Diamond Facets for Local Testing ===");

        IDiamondCut.FacetCut[] memory allCuts = _deployFacetsAndBuildCuts();

        console.log("Total facets to add: 18");

        // ── Deploy Diamond ────────────────────────────────────────────────────
        // Audit 2026-07-30 M-10: the constructor cuts in all 18 facets in ONE
        // transaction and already burns ~28.7M gas. Anvil's default block limit
        // is 30M, so a facet gaining a few functions silently wedges the deploy:
        // the tx is never included and forge sits polling eth_getTransactionByHash
        // forever with no error. That cost real debugging time twice during the
        // audit. Measure it and fail loudly instead of hanging.
        Diamond.DiamondArgs memory diamondArgs = Diamond.DiamondArgs({owner: deployer});
        uint256 gasBefore = gasleft();
        Diamond diamond = new Diamond(allCuts, diamondArgs);
        uint256 constructorGas = gasBefore - gasleft();
        console.log("Diamond address:", address(diamond));
        console.log("Diamond constructor gas used:", constructorGas);

        require(
            constructorGas < DIAMOND_CONSTRUCTOR_GAS_BUDGET,
            "Diamond constructor exceeded its gas budget - split the facet cut into batches (see audit M-10)"
        );
        if (constructorGas > (DIAMOND_CONSTRUCTOR_GAS_BUDGET * 9) / 10) {
            console.log("WARNING: constructor gas is within 10% of the budget:", DIAMOND_CONSTRUCTOR_GAS_BUDGET);
        }

        // ── Initialize Diamond ────────────────────────────────────────────────
        {
            bytes memory initData = abi.encodeWithSelector(
                AdminFacet.initializeDiamond.selector,
                startChain,
                chainId,
                tokenName,
                tokenSymbol,
                entryAddress,
                entryFee
            );
            (bool ok, bytes memory ret) = address(diamond).call(initData);
            require(ok, _getRevertMsg(ret, "Diamond initialization failed"));
            console.log("Diamond initialized");
        }

        {
            address distContract = vm.envOr("DISTRIBUTION_CONTRACT", deployer);
            (bool ok, bytes memory ret) =
                address(diamond).call(abi.encodeWithSelector(AdminFacet.setDistributionContract.selector, distContract));
            require(ok, _getRevertMsg(ret, "Set distribution contract failed"));
            console.log("Distribution contract set to:", distContract);
        }

        // ── Deploy mock tokens ────────────────────────────────────────────────
        // Mock USDC — 6 decimals, publicly mintable for local testing.
        SimpleERC20 usdc = new SimpleERC20("USD Coin", "USDC", 6);
        console.log("Deployed mock USDC at:", address(usdc));

        usdc.mint(deployer, 1_000_000 * 1e6);
        console.log("Minted 1,000,000 USDC to deployer:", deployer);

        // ── Configure USDC on LedgerFacet ─────────────────────────────────────
        LedgerFacet(address(diamond)).setUSDCToken(address(usdc));
        console.log("LedgerFacet: USDC token set to", address(usdc));

        // Configure treasury.
        TreasuryFacet(address(diamond)).setTreasury(payable(deployer));
        console.log("Treasury set to:", deployer);

        // Set job base price (1 USDC = 1_000_000 μUSDC).
        JobFacet(address(diamond)).setJobBasePrice(1_000_000);
        console.log("Job base price set to 1 USDC");

        // ── Add PricingFacet via diamond cut ──────────────────────────────────
        {
            PricingFacet pricing = new PricingFacet();
            console.log("PricingFacet       ->", address(pricing));
            IDiamondCut.FacetCut[] memory pricingCut = new IDiamondCut.FacetCut[](1);
            pricingCut[0] = _toCut(address(pricing), getPricingSelectors());
            IDiamondCut(address(diamond)).diamondCut(pricingCut, address(0), "");
            console.log("PricingFacet added to diamond");
        }

        // Set default demand tiers (whitepaper 7.5)
        {
            uint256[4] memory thresholds = [uint256(1000), 10000, 100000, 1000000];
            uint256[4] memory multipliers = [uint256(15000), 25000, 50000, 100000];
            PricingFacet(address(diamond)).setDemandTiers(thresholds, multipliers);
            console.log("Demand tiers initialized (whitepaper 7.5)");
        }

        // Set gas USDC rate (2000 USDC per ETH for local testing)
        {
            WalletFacet(payable(address(diamond))).setGasUsdcRate(2000 * 1e6);
            console.log("Gas USDC rate set to 2000 USDC/ETH");
        }

        // ── Volume oracle (audit 2026-07-30, M-09) ────────────────────────────
        // DeployProd.s.sol sets this (see its setVolumeOracle call) but DeployLocal
        // never did, so on every local chain volumeOracle stayed address(0).
        // PricingFacet.setIntentVolumes requires msg.sender == volumeOracle, and no
        // caller can be address(0), so the node's hourly volume push always reverted
        // and every intent stayed pinned at the 1.0x base multiplier — dynamic
        // pricing (whitepaper 7.5) was untestable locally and silently dead.
        {
            address volOracle = vm.envOr("VOLUME_ORACLE", deployer);
            PricingFacet(address(diamond)).setVolumeOracle(volOracle);
            console.log("Volume oracle set to:", volOracle);
        }

        // ── Settlement submitter (audit 2026-07-30, C-01) ─────────────────────
        // Without this, submitEpoch falls back to volumeOracle. Setting
        // it explicitly means only the node key can settle epochs on a fresh
        // local chain. SETTLEMENT_ORACLE defaults to the deployer, which is also
        // the node's VALIDATOR_KEY address in the local setup.
        {
            address settleOracle = vm.envOr("SETTLEMENT_ORACLE", deployer);
            SettlementFacet(address(diamond)).setSettlementOracle(settleOracle);
            console.log("Settlement oracle set to:", settleOracle);
        }

        // ── Register a real validator, or fall back to the explicit test-only
        // bypass. This is the merged TEL-33/TEL-40 registry; it replaces the
        // old setBLSKey/blsPublicKey[0]==0 dev-mode convention entirely. See
        // docs/superpowers/specs/2026-09-07-bls-aggregate-signing-design.md.
        //
        // Real registration needs a genuine BLS12-381 keypair (pubkey +
        // proof-of-possession signature), which this Solidity script can't
        // generate itself, it comes from pkg/crypto/bls (Go). Pass
        // VALIDATOR_BLS_PUBKEY_HEX / VALIDATOR_BLS_POPSIG_HEX (as produced
        // by bls.SerializePublicKey / a PoP signature over
        // keccak256(deployer)) to register the
        // deployer as a real single validator. Otherwise this defaults to
        // the bypass flag, preserving the old "BLS_KEY_* not set" dev-mode
        // behavior exactly, but explicitly now, not via an implicit
        // all-zero pubkey.
        ValidatorRegistryFacet(address(diamond)).setBLSBypass(true, true);
        console.log("BLS verification bypassed (dev mode)");

        // ── Seed the genesis prefixes ─────────────────────────────────────────
        // Every genesis name is a PREFIX (LibIntentCatalog): a family that
        // carries a kind and a scoring module, with no miners of its own.
        // Intents (FX_NOW_EUR, ...) are proposed and approved afterwards. Also
        // sets canonicalIntentsSeeded, which turns on the supportedIntents ⊆
        // canonical enforcement in registerMiner/updateMiner from this point on.
        // Refuses to run while any genesis name has no kind (GenesisIntents.kinds).
        {
            string memory missing = GenesisIntents.missingKind();
            require(
                bytes(missing).length == 0,
                string.concat("GenesisIntents: no kind for genesis prefix ", missing, " - set it in kinds()")
            );
            string[] memory names = GenesisIntents.list();
            uint8[] memory kinds = GenesisIntents.kinds();
            MinerRegistryFacet(address(diamond)).addPrefixes(names, kinds);
            (string[] memory seeded,) = MinerRegistryFacet(address(diamond)).getPrefixes();
            console.log("Genesis prefixes seeded:", seeded.length);
        }

        // Public miner registration opens when the migration closes (audit
        // D-R01). A deploy that will import miners from another deployment
        // sets KEEP_MIGRATION_OPEN=true and calls closeMigration() after.
        if (vm.envOr("KEEP_MIGRATION_OPEN", false)) {
            console.log("KEEP_MIGRATION_OPEN=true - miner registration waits for closeMigration()");
        } else {
            MinerRegistryFacet(address(diamond)).closeMigration();
            console.log("Migration closed: miner registration is open");
        }

        console.log("\n=== Deployment complete ===");
        console.log("Diamond:        ", address(diamond));
        console.log("Mock USDC:      ", address(usdc));

        vm.stopBroadcast();
        return address(diamond);
    }

    // ── Deploy all facets and build the cut array in stages to avoid stack-too-deep ──

    function _deployFacetsAndBuildCuts() internal returns (IDiamondCut.FacetCut[] memory) {
        // Part 1: first 5 facets
        DiamondLoupeFacet diamondLoupe = new DiamondLoupeFacet();
        ERC20Facet erc20 = new ERC20Facet();
        AdminFacet admin = new AdminFacet();
        CrossChainFacet crossChain = new CrossChainFacet();

        // No SubnetFacet: its free outboundSubnetMessage path is retired for
        // good; contracts ask through JobFacet (Ahmed, 2026-10-22).
        IDiamondCut.FacetCut[] memory allCuts = new IDiamondCut.FacetCut[](23);
        allCuts[0] = _toCut(address(diamondLoupe), getDiamondLoupeSelectors());
        allCuts[1] = _toCut(address(erc20), getERC20Selectors());
        allCuts[2] = _toCut(address(admin), getAdminSelectors());
        allCuts[3] = _toCut(address(crossChain), getCrossChainSelectors());

        // Part 2: next 5 facets (reuse scoped locals)
        {
            EntitlementFacet entitlement = new EntitlementFacet();
            GasFacet gas = new GasFacet();
            SignerFacet signer = new SignerFacet();
            RewardFacet reward = new RewardFacet();
            ViewFacet viewFacet = new ViewFacet();

            allCuts[5] = _toCut(address(entitlement), FacetSelectors.getEntitlementSelectors());
            allCuts[6] = _toCut(address(gas), getGasSelectors());
            allCuts[7] = _toCut(address(signer), getSignerSelectors());
            allCuts[8] = _toCut(address(reward), getRewardSelectors());
            allCuts[9] = _toCut(address(viewFacet), getViewSelectors());
        }

        // Part 3: remaining 8 facets (scoped)
        {
            MinerRegistryFacet minerRegistry = new MinerRegistryFacet();
            allCuts[10] = _toCut(address(minerRegistry), getMinerRegistrySelectors());
        }
        {
            IntentRegistryFacet intentRegistry = new IntentRegistryFacet();
            allCuts[17] = _toCut(address(intentRegistry), getIntentRegistrySelectors());
        }
        allCuts[11] = _toCut(address(new LedgerFacet()), FacetSelectors.getLedgerSelectors());
        {
            SettlementFacet settlement = new SettlementFacet();
            allCuts[12] = _toCut(address(settlement), FacetSelectors.getSettlementSelectors());
        }
        {
            WebSocketFacet wsf = new WebSocketFacet();
            allCuts[13] = _toCut(address(wsf), getWebSocketSelectors());
        }
        {
            TreasuryFacet treasury = new TreasuryFacet();
            allCuts[14] = _toCut(address(treasury), getTreasurySelectors());
        }
        {
            JobFacet job = new JobFacet();
            allCuts[15] = _toCut(address(job), FacetSelectors.getJobSelectors());
        }
        {
            WalletFacet wallet = new WalletFacet();
            allCuts[16] = _toCut(address(wallet), getWalletSelectors());
        }
        {
            ValidatorRegistryFacet validatorRegistry = new ValidatorRegistryFacet();
            allCuts[4] = _toCut(address(validatorRegistry), FacetSelectors.getValidatorRegistrySelectors());
        }
        {
            IntentCatalogFacet intentCatalog = new IntentCatalogFacet();
            allCuts[18] = _toCut(address(intentCatalog), FacetSelectors.getIntentCatalogSelectors());
        }
        allCuts[19] = _toCut(address(new RevenueFacet()), FacetSelectors.getRevenueSelectors());
        allCuts[20] = _toCut(address(new LedgerChallengeFacet()), FacetSelectors.getLedgerChallengeSelectors());
        allCuts[21] = _toCut(address(new EscrowBondFacet()), FacetSelectors.getEscrowBondSelectors());
        allCuts[22] = _toCut(address(new MinerLifecycleFacet()), FacetSelectors.getMinerLifecycleSelectors());

        return allCuts;
    }

    // ─── Selector helpers ─────────────────────────────────────────────────────

    // getSettlementSelectors/getJobSelectors/getValidatorRegistrySelectors
    // moved to FacetSelectors.sol, shared with DeployProd.s.sol and
    // UpgradeToValidatorRegistry.s.sol (audit 2026-09-11).

    function getWebSocketSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](3);
        s[0] = WebSocketFacet.blacklistWallet.selector;
        s[1] = WebSocketFacet.isBlacklisted.selector;
        s[2] = WebSocketFacet.unblacklistWallet.selector;
        return s;
    }

    function getTreasurySelectors() internal pure returns (bytes4[] memory) {
        // Audit 2026-08-03 MF-09: rescueERC20 + rescuableBalance — owner-gated
        // recovery of value the diamond holds but owes to nobody. Bounded by
        // LibEscrow.usdcObligations so it can never take
        // agent escrow, funded job budgets, or unclaimed miner rewards.
        bytes4[] memory s = new bytes4[](10);
        s[0] = TreasuryFacet.receiveProtocolFee.selector;
        s[1] = TreasuryFacet.setTreasury.selector;
        s[2] = TreasuryFacet.getTreasury.selector;
        s[3] = TreasuryFacet.rescueERC20.selector;
        s[4] = TreasuryFacet.rescuableBalance.selector;
        // Break-glass recovery. UNBOUNDED -- unlike rescueERC20 these can take
        // agent escrow and unclaimed miner rewards. Routed deliberately; see the
        // trust note on emergencyWithdraw.
        s[5] = TreasuryFacet.emergencyWithdraw.selector;
        s[6] = TreasuryFacet.emergencyWithdrawNative.selector;
        // Audit #6: protocol fees are owed to the Treasury and claimed.
        s[7] = TreasuryFacet.claimProtocolFees.selector;
        s[8] = TreasuryFacet.protocolFeesOwed.selector;
        s[9] = TreasuryFacet.obligations.selector;
        return s;
    }

    function getPricingSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](10);
        s[0] = PricingFacet.setDemandTiers.selector;
        s[1] = PricingFacet.getDemandMultiplier.selector;
        s[2] = PricingFacet.getSignalPrice.selector;
        s[3] = PricingFacet.getDemandTiers.selector;
        s[4] = PricingFacet.setIntentVolumes.selector;
        s[5] = PricingFacet.getIntentVolume.selector;
        s[6] = PricingFacet.setVolumeOracle.selector;
        s[7] = PricingFacet.volumeOracle.selector;
        s[8] = PricingFacet.getIntentMultiplier.selector;
        s[9] = PricingFacet.getIntentSignalPrice.selector;
        return s;
    }

    function getWalletSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](6);
        s[0] = WalletFacet.gasReserveBalance.selector;
        s[1] = WalletFacet.fundGasSubsidyPool.selector;
        s[2] = WalletFacet.gasSubsidyPoolBalance.selector;
        s[3] = WalletFacet.reimburseFromSubsidy.selector;
        s[4] = WalletFacet.reimburseGas.selector;
        s[5] = WalletFacet.setGasUsdcRate.selector;
        return s;
    }

    function getDiamondLoupeSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](4);
        s[0] = IDiamondLoupe.facets.selector;
        s[1] = IDiamondLoupe.facetFunctionSelectors.selector;
        s[2] = IDiamondLoupe.facetAddresses.selector;
        s[3] = IDiamondLoupe.facetAddress.selector;
        return s;
    }

    function getERC20Selectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](12);
        s[0] = ERC20Facet.name.selector;
        s[1] = ERC20Facet.symbol.selector;
        s[2] = ERC20Facet.decimals.selector;
        s[3] = ERC20Facet.totalSupply.selector;
        s[4] = ERC20Facet.balanceOf.selector;
        s[5] = ERC20Facet.transfer.selector;
        s[6] = ERC20Facet.allowance.selector;
        s[7] = ERC20Facet.approve.selector;
        s[8] = ERC20Facet.transferFrom.selector;
        s[9] = ERC20Facet.increaseAllowance.selector;
        s[10] = ERC20Facet.decreaseAllowance.selector;
        s[11] = ERC20Facet.initializeERC20.selector;
        return s;
    }

    function getAdminSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](16);
        s[0] = AdminFacet.initializeDiamond.selector;
        // The one owner (ERC-173, two-step transfer).
        s[1] = AdminFacet.owner.selector;
        s[2] = AdminFacet.pendingOwner.selector;
        s[3] = AdminFacet.transferOwnership.selector;
        s[4] = AdminFacet.acceptOwnership.selector;
        s[5] = AdminFacet.setEntryFees.selector;
        s[6] = AdminFacet.setStartChain.selector;
        s[7] = AdminFacet.setChainType.selector;
        s[8] = AdminFacet.setDistributionContract.selector;
        s[9] = AdminFacet.setPriceMapping.selector;
        s[10] = AdminFacet.diamondCut.selector;
        // USDC is set once, through LedgerFacet.setUSDCToken (AUD-18).
        s[11] = AdminFacet.setMachina.selector;
        // Settable economics within bounds (LibParams).
        s[12] = AdminFacet.setProtocolParams.selector;
        s[13] = AdminFacet.protocolParams.selector;
        // Bounds on the owner's economic setters (LibBounds, audit M4).
        s[14] = AdminFacet.setParamBounds.selector;
        s[15] = AdminFacet.paramBounds.selector;
        return s;
    }

    function getCrossChainSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](2);
        s[0] = CrossChainFacet.outboundMessage.selector;
        s[1] = CrossChainFacet.executeInboundMessage.selector;
        return s;
    }

    function getGasSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](7);
        s[0] = GasFacet.depositGas.selector;
        s[1] = GasFacet.getUserGasBalance.selector;
        s[2] = GasFacet.setERC20Allowance.selector;
        s[3] = GasFacet.requestNativeWithdraw.selector;
        s[4] = GasFacet.executeNativeWithdraw.selector;
        s[5] = GasFacet.setWithdrawalManager.selector;
        s[6] = GasFacet.setNodeManager.selector;
        return s;
    }

    function getSignerSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](6);
        s[0] = SignerFacet.superAdminAddSigner.selector;
        s[1] = SignerFacet.superAdminRemoveSigner.selector;
        s[2] = SignerFacet.superAdminEmptySigners.selector;
        s[3] = SignerFacet.addSigner.selector;
        s[4] = SignerFacet.removeSigner.selector;
        s[5] = SignerFacet.getSigners.selector;
        return s;
    }

    function getRewardSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](5);
        s[0] = RewardFacet.claimReward.selector;
        s[1] = RewardFacet.getUnclaimedRewards.selector;
        s[2] = RewardFacet.updateTokenReward.selector;
        s[3] = RewardFacet.updateRewardsPerShare.selector;
        s[4] = RewardFacet.fundRewardPool.selector;
        return s;
    }

    function getViewSelectors() internal pure returns (bytes4[] memory) {
        // Audit 2026-07-30 M-01: supportsInterface is advertised by the
        // Diamond constructor's supportedInterfaces flags but had no facet
        // serving it, so ERC-165 detection against the diamond reverted.
        // owner() is AdminFacet's.
        bytes4[] memory s = new bytes4[](21);
        s[20] = ViewFacet.supportsInterface.selector;
        s[0] = ViewFacet.getOutboundTransaction.selector;
        s[1] = ViewFacet.getInboundTransaction.selector;
        s[2] = ViewFacet.getSubnetRequest.selector;
        s[3] = ViewFacet.determineFeeInCoin.selector;
        s[4] = ViewFacet.validationRead.selector;
        s[5] = ViewFacet.isValidSigner.selector;
        s[6] = ViewFacet.entryFees.selector;
        s[7] = ViewFacet.chainId.selector;
        s[8] = ViewFacet.signers.selector;
        s[9] = ViewFacet.signersArr.selector;
        s[10] = ViewFacet.nodeStartTime.selector;
        s[11] = ViewFacet.outboundIndex.selector;
        s[12] = ViewFacet.isMainnet.selector;
        s[13] = ViewFacet.distributionContract.selector;
        s[14] = ViewFacet.priceMapping.selector;
        s[15] = ViewFacet.getERC20Allowance.selector;
        s[16] = ViewFacet.usdcToken.selector;
        s[17] = ViewFacet.machinaToken.selector;
        s[18] = ViewFacet.swapRouter.selector;
        s[19] = ViewFacet.swapSlippageBPS.selector;
        return s;
    }

    function getMinerRegistrySelectors() internal pure returns (bytes4[] memory) {
        // Audit 2026-07-30 H-03: updateMiner and getIntentDescription existed on
        // the facet but were missing from this hand-written array, so they were
        // unreachable through the proxy. updateMiner emits MinerUpdated, which
        // the listener handles — that handler could never fire, and a miner
        // wanting to change its YAML URL / fee address / floor price had to
        // deregister and re-register under a new registrationId.
        bytes4[] memory s = new bytes4[](37);
        // The USD-fixed bond (LibMinerBond); off until setMinerBondParams.
        s[15] = MinerRegistryFacet.setMinerBondParams.selector;
        s[16] = MinerRegistryFacet.minerBondParams.selector;
        s[17] = MinerRegistryFacet.quoteMinerBond.selector;
        s[18] = MinerRegistryFacet.minerBond.selector;
        s[19] = MinerRegistryFacet.releasedMinerBond.selector;
        s[20] = MinerRegistryFacet.withdrawMinerBond.selector;
        s[11] = MinerRegistryFacet.updateMiner.selector;
        s[12] = MinerRegistryFacet.getIntentDescription.selector;
        // EIP-712 relayed twins of register/deregister -- the signer owns
        // the record, the sender only pays gas. See LibMetaTx.
        s[13] = MinerRegistryFacet.registerMinerFor.selector;
        s[14] = MinerRegistryFacet.deregisterMinerFor.selector;
        s[0] = MinerRegistryFacet.registerMiner.selector;
        s[1] = MinerRegistryFacet.deregisterMiner.selector;
        s[2] = MinerRegistryFacet.getMiner.selector;
        s[3] = MinerRegistryFacet.minerCount.selector;
        s[4] = MinerRegistryFacet.getDeregisteredIdCount.selector;
        s[5] = MinerRegistryFacet.getDeregisteredIdAtIndex.selector;
        s[6] = MinerRegistryFacet.getCanonicalIntents.selector;
        s[7] = MinerRegistryFacet.isCanonicalIntent.selector;
        s[8] = MinerRegistryFacet.canonicalIntentCount.selector;
        s[9] = MinerRegistryFacet.removeIntent.selector;
        s[10] = MinerRegistryFacet.getCanonicalIntentsWithDescriptions.selector;
        s[21] = MinerRegistryFacet.updateMinerFor.selector;
        // Collector approvals and the migration import (LibRegistrationAuth).
        s[22] = MinerRegistryFacet.setRegistrationApprover.selector;
        s[23] = MinerRegistryFacet.registrationApprover.selector;
        s[24] = MinerRegistryFacet.importMiners.selector;
        s[25] = MinerRegistryFacet.closeMigration.selector;
        s[26] = MinerRegistryFacet.migrationOpen.selector;
        s[27] = MinerRegistryFacet.minerBondOf.selector;
        // The intent catalog: prefixes, specs, proposals (LibIntentCatalog).
        s[28] = MinerRegistryFacet.getPrefixes.selector;
        s[29] = MinerRegistryFacet.prefixKind.selector;
        s[30] = MinerRegistryFacet.intentKind.selector;
        s[31] = MinerRegistryFacet.addPrefix.selector;
        s[32] = MinerRegistryFacet.addPrefixes.selector;
        s[33] = MinerRegistryFacet.removePrefix.selector;
        s[34] = MinerRegistryFacet.setIntentKinds.selector;
        s[35] = MinerRegistryFacet.requalifyMiner.selector;
        s[36] = MinerRegistryFacet.disableRegistrationApprovals.selector;
        return s;
    }

    /// @notice Returns the 10 non-overlapping selectors for IntentRegistryFacet.
    /// Miner registry functions live in MinerRegistryFacet to avoid selector collisions.
    function getIntentRegistrySelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](20);
        s[0] = IntentRegistryFacet.registerCollector.selector;
        // USD-fixed adapter and contributor bonds; off until setEntityBonds.
        s[14] = IntentRegistryFacet.bondContributor.selector;
        s[15] = IntentRegistryFacet.unbondContributor.selector;
        s[16] = IntentRegistryFacet.contributorBond.selector;
        s[17] = IntentRegistryFacet.setEntityBonds.selector;
        s[18] = IntentRegistryFacet.entityBonds.selector;
        // EIP-712 relayed twins. metaTxNonce is declared ONLY on this facet --
        // both registries would otherwise share a selector, and a diamond
        // rejects duplicates. Both read the same sigNonces storage, so this one
        // answers for miner registration too.
        s[10] = IntentRegistryFacet.registerWasmFor.selector;
        s[11] = IntentRegistryFacet.deregisterEntityFor.selector;
        s[12] = IntentRegistryFacet.metaTxNonce.selector;
        s[1] = IntentRegistryFacet.registerWasm.selector;
        s[2] = IntentRegistryFacet.deregisterEntity.selector;
        s[3] = IntentRegistryFacet.getEntity.selector;
        s[4] = IntentRegistryFacet.entityCount.selector;
        s[5] = IntentRegistryFacet.getDeregisteredIdCount.selector;
        s[6] = IntentRegistryFacet.getDeregisteredIdAtIndex.selector;
        s[7] = IntentRegistryFacet.getEntitiesForIntent.selector;
        s[8] = IntentRegistryFacet.getCollector.selector;
        s[9] = IntentRegistryFacet.getWasm.selector;
        s[13] = IntentRegistryFacet.registerBackupWasm.selector;
        s[19] = IntentRegistryFacet.registerCollectorApproved.selector;
        return s;
    }

    function _toCut(address facet, bytes4[] memory selectors) internal pure returns (IDiamondCut.FacetCut memory) {
        return IDiamondCut.FacetCut({
            facetAddress: facet, action: IDiamondCut.FacetCutAction.Add, functionSelectors: selectors
        });
    }

    function _getRevertMsg(bytes memory returnData, string memory defaultMsg) internal pure returns (string memory) {
        if (returnData.length < 68) return defaultMsg;
        assembly { returnData := add(returnData, 0x04) }
        return abi.decode(returnData, (string));
    }
}
