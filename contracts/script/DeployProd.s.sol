// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Script.sol";
import "forge-std/console.sol";
import "../evm/facets/AdminFacet.sol";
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
import "./AtomicDiamondDeploy.sol";

contract DeployProd is Script {
    function run() external virtual returns (address) {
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
        // The dev and test chains. Every safety check below holds on every
        // other chain, Ethereum or not (Talha 11-04 #5).
        bool testChain = block.chainid == 31337 || block.chainid == 11155111 || block.chainid == 84532;

        console.log("=== Deploying Diamond Facets for Production ===");

        IDiamondCut.FacetCut[] memory allCuts = _deployFacetsAndBuildCuts();

        console.log("Total facets to add:", allCuts.length);

        // ── Deploy and initialize the diamond in ONE transaction ──────────────
        // The Diamond constructor makes the deployer the owner (ERC-173), and
        // anyone may call initializeDiamond until it has run (see
        // AtomicDiamondDeploy).
        //
        // That transaction installs only the loupe and AdminFacet (initialize,
        // the owner functions, diamondCut); the owner then adds every other
        // facet, one cut per transaction. Each selector is a new storage slot,
        // and since Glamsterdam (live on Sepolia) prices new storage about 5x
        // higher, all 13 facets at once cost ~30M gas: over EIP-7825's 16.8M
        // transaction cap.
        IDiamondCut.FacetCut[] memory firstCuts = new IDiamondCut.FacetCut[](2);
        firstCuts[0] = allCuts[0]; // DiamondLoupeFacet
        firstCuts[1] = allCuts[1]; // AdminFacet
        Diamond diamond = Diamond(
            payable(_deployDiamond(
                    firstCuts,
                    deployer,
                    abi.encodeWithSelector(
                        AdminFacet.initializeDiamond.selector,
                        startChain,
                        chainId,
                        tokenName,
                        tokenSymbol,
                        entryAddress,
                        entryFee
                    )
                ))
        );
        console.log("Diamond address (created and initialized in one transaction):", address(diamond));

        // One cut per transaction, from the owner.
        for (uint256 i = 2; i < allCuts.length; i++) {
            IDiamondCut.FacetCut[] memory cut = new IDiamondCut.FacetCut[](1);
            cut[0] = allCuts[i];
            IDiamondCut(address(diamond)).diamondCut(cut, address(0), "");
        }

        {
            address distContract = vm.envOr("DISTRIBUTION_CONTRACT", deployer);
            (bool ok, bytes memory ret) =
                address(diamond).call(abi.encodeWithSelector(AdminFacet.setDistributionContract.selector, distContract));
            require(ok, _getRevertMsg(ret, "Set distribution contract failed"));
            console.log("Distribution contract set to:", distContract);
        }

        // ── USDC ──────────────────────────────────────────────────────────────
        // Mainnet must settle in the chain's canonical USDC (the node refuses to
        // start otherwise). Set USDC_ADDRESS to use it. The node quotes whatever
        // token the diamond is bound to, but a facilitator may refuse a token it
        // does not recognise. Left unset on a test chain, we fall back to a
        // publicly mintable mock so local/anvil runs keep working unchanged.
        address usdcAddr = vm.envOr("USDC_ADDRESS", address(0));
        if (usdcAddr == address(0)) {
            require(testChain, "set USDC_ADDRESS: a mock USDC only on test chains (31337, 11155111, 84532)");
            SimpleERC20 mockUsdc = new SimpleERC20("USD Coin", "USDC", 6);
            usdcAddr = address(mockUsdc);
            console.log("Deployed mock USDC at:", usdcAddr);

            mockUsdc.mint(deployer, 1_000_000 * 1e6);
            console.log("Minted 1,000,000 USDC to deployer:", deployer);
        } else {
            require(
                testChain || (usdcAddr.code.length > 0 && SimpleERC20(usdcAddr).decimals() == 6),
                "live chain: USDC_ADDRESS must be a deployed 6-decimal token"
            );
            console.log("Using externally supplied USDC at:", usdcAddr);
        }

        // ── Configure USDC on LedgerFacet ─────────────────────────────────────
        LedgerFacet(address(diamond)).setUSDCToken(usdcAddr);
        console.log("LedgerFacet: USDC token set to", usdcAddr);

        // Configure treasury.
        // The deployer is a hot key meant to be retired (audit 2026-10-31 #9).
        address treasury = vm.envOr("TREASURY", deployer);
        require(testChain || treasury != deployer, "live chain: set TREASURY to the Treasury Safe");
        TreasuryFacet(address(diamond)).setTreasury(payable(treasury));
        console.log("Treasury set to:", treasury);

        // ── Add PricingFacet via diamond cut ──────────────────────────────────
        {
            PricingFacet pricing = new PricingFacet();
            console.log("PricingFacet       ->", address(pricing));
            IDiamondCut.FacetCut[] memory pricingCut = new IDiamondCut.FacetCut[](1);
            pricingCut[0] = _toCut(address(pricing), getPricingSelectors());
            IDiamondCut(address(diamond)).diamondCut(pricingCut, address(0), "");
            console.log("PricingFacet added to diamond");
        }

        // Every launch value, from env (_setValues).
        _setValues(address(diamond), testChain);

        // Live chains must name the watcher's key and pace blocks.
        {
            // The watcher's key: it may veto every pending root and pause (guardianHalt).
            address guardian = vm.envOr("LEDGER_GUARDIAN", address(0));
            _requireLedgerSafety(testChain, guardian, _blockSpacing(testChain));
            if (guardian != address(0)) {
                LedgerFacet(address(diamond)).setLedgerGuardian(guardian);
                console.log("Ledger guardian set to:", guardian);
            }
        }

        // ── Settlement oracle setup (audit 2026-07-30 C-01) ───────────────────
        // DeployProd never set this, so a prod diamond fell through to the
        // volumeOracle fallback in _enforceCanSubmitEpoch. Setting it explicitly
        // makes the settlement authority a deliberate choice rather than a
        // coincidence of both roles happening to be the same key. This is also the
        // address JobFacet.transitionToTerminal is gated on (MF-11).
        //
        // Chain 1 (audits A-08, AUD-04): the node key is hot, the admin is not.
        // SETTLEMENT_ORACLE must name the node key, never the deployer.
        address settleOracle = vm.envOr("SETTLEMENT_ORACLE", deployer);
        require(
            testChain || settleOracle != deployer,
            "live chain: set SETTLEMENT_ORACLE to the node key; the admin must not be it"
        );
        SettlementFacet(address(diamond)).setSettlementOracle(settleOracle);
        console.log("Settlement oracle set to:", settleOracle);

        // ── Volume oracle setup ───────────────────────────────────────────────
        // The node key pushes the volumes, so it defaults to the settlement
        // oracle; VOLUME_ORACLE names another key.
        {
            address volumeOracle = vm.envOr("VOLUME_ORACLE", settleOracle);
            require(testChain || volumeOracle != deployer, "live chain: the volume oracle must not be the admin");
            PricingFacet(address(diamond)).setVolumeOracle(volumeOracle);
            console.log("Volume oracle set to:", volumeOracle);
        }

        _seatValidator(address(diamond), testChain);
        _bondAttester(address(diamond), testChain, settleOracle);

        // ── Seed the genesis prefixes ─────────────────────────────────────────
        // Every genesis name is a PREFIX (LibIntentCatalog): a family that
        // carries a kind and a scoring module, with no miners of its own.
        // Intents (FX_NOW_EUR, ...) are proposed and approved afterwards, each
        // with its description (what the LLM extractor classifies a prompt
        // against). Also sets canonicalIntentsSeeded, which turns on the
        // supportedIntents ⊆ canonical enforcement in registerMiner/updateMiner.
        // Refuses to run while any genesis name has no kind (GenesisIntents.kinds).
        {
            string memory missing = GenesisIntents.missingKind();
            require(
                bytes(missing).length == 0,
                string.concat("GenesisIntents: no kind for genesis prefix ", missing, " - set it in kinds()")
            );
            string[] memory genesisNames = GenesisIntents.list();
            uint8[] memory genesisKinds = GenesisIntents.kinds();
            // Chunked to stay well under EIP-7825's 16.8M transaction cap at
            // Glamsterdam storage pricing (a prefix is a few new slots).
            for (uint256 start = 0; start < genesisNames.length; start += 12) {
                uint256 end = start + 12;
                if (end > genesisNames.length) end = genesisNames.length;
                string[] memory names = new string[](end - start);
                uint8[] memory kinds = new uint8[](end - start);
                for (uint256 i = start; i < end; i++) {
                    names[i - start] = genesisNames[i];
                    kinds[i - start] = genesisKinds[i];
                }
                MinerRegistryFacet(address(diamond)).addPrefixes(names, kinds);
            }
            (string[] memory seeded,) = MinerRegistryFacet(address(diamond)).getPrefixes();
            console.log("Genesis prefixes seeded:", seeded.length);
        }

        // Public miner registration opens when the migration closes (audit
        // D-R01). A deploy that will import miners from another deployment
        // sets KEEP_MIGRATION_OPEN=true and calls closeMigration() after.
        // Seeding the prefixes armed the "every supportedIntent is canonical"
        // rule, and a prefix is not an intent: until the catalog lands
        // (RegisterIntentCatalog.s.sol, once per file in script/intents/),
        // every registerMiner reverts.
        uint256 intentCount = MinerRegistryFacet(address(diamond)).canonicalIntentCount();
        if (vm.envOr("KEEP_MIGRATION_OPEN", false)) {
            console.log("KEEP_MIGRATION_OPEN=true - miner registration waits for closeMigration()");
        } else {
            MinerRegistryFacet(address(diamond)).closeMigration();
            console.log("Migration closed: miner registration is open");
        }
        if (intentCount == 0) {
            console.log("!! NO INTENTS YET: no miner can register until RegisterIntentCatalog has run");
            console.log("!! for every file in script/intents/ (general.json covers every genesis family)");
        }

        console.log("\n=== Deployment complete ===");
        console.log("Diamond:        ", address(diamond));
        console.log("USDC:           ", usdcAddr);

        vm.stopBroadcast();
        return address(diamond);
    }

    /// Decision 2: no BLS bypass on a live chain. Our validator is seated by
    /// name (approveValidatorSeat) while registration stays closed; its manager
    /// then registers with the operator's BLS key (script/SeatValidator.s.sol).
    /// The stake token is whatever VALIDATOR_STAKE_TOKEN names (undecided).
    /// GENESIS_BLS_BYPASS=true stays for the test chains' local nodes.
    function _seatValidator(address d, bool testChain) internal {
        bool bypass = vm.envOr("GENESIS_BLS_BYPASS", false);
        require(testChain || !bypass, "live chain: no BLS bypass (decision 2); seat the validator instead");
        if (bypass) {
            ValidatorRegistryFacet(d).setBLSBypass(true, true);
            console.log("Test chain: BLS verification bypassed");
        }
        address stake = vm.envOr("VALIDATOR_STAKE_TOKEN", address(0));
        address manager = vm.envOr("VALIDATOR_MANAGER", address(0));
        require(testChain || (stake != address(0) && manager != address(0)), "live chain: set VALIDATOR_STAKE_TOKEN and VALIDATOR_MANAGER");
        if (stake != address(0)) AdminFacet(d).setMachina(stake);
        if (manager != address(0)) {
            ValidatorRegistryFacet(d).approveValidatorSeat(manager, true);
            console.log("Validator seat approved for manager:", manager);
        }
    }

    /// Decisions 9 and 16: bonds from escrow need the co-signer; it is our
    /// operator (the settlement key) unless BOND_ATTESTER names another.
    function _bondAttester(address d, bool testChain, address settleOracle) internal {
        address attester = vm.envOr("BOND_ATTESTER", testChain ? address(0) : settleOracle);
        if (attester != address(0)) {
            EscrowBondFacet(d).setBondAttester(attester);
            console.log("Bond attester:", attester);
        }
    }

    /// Every launch value, from env. Defaults: the Base launch values Ahmad
    /// decided on 18 Dec 2026 (bonds 1 / 0.10 with no volume discount, adapter
    /// 1, demand 1x, miner floor 0.001, 6 h spacing and 12 h veto window on a
    /// live chain). A live chain must be given the job price, charge limit and
    /// cap (decision 7, provisional), and refund price: no silent default for
    /// them (audit A-06; Monad needs a higher refund price). Charge limit and cap, block spacing,
    /// veto window and refund price stay off on the test chains unless given.
    /// The diamond's bounds (LibBounds, LibParams) still apply.
    function _setValues(address d, bool testChain) internal {
        // Resolving a job may cost more gas than 1 USDC brings in (audit A-06).
        uint256 jobPrice = _liveEnvUint("JOB_BASE_PRICE_USDC", 1e6, testChain);
        JobFacet(d).setJobBasePrice(jobPrice);
        console.log("Job base price (micro-USDC):", jobPrice);
        AdminFacet(d).setProtocolParams(_protocolParams());
        console.log("Job callback gas:", _protocolParams().jobCallbackGas);

        // Bonds in USDC (Ahmed 2026-10-14; adapter $0.10, Ahmad 2026-12-02). A
        // released bond waits, so a flash loan cannot post and take one back.
        MinerRegistryFacet(d)
            .setMinerBondParams(
                LibMinerBond.Params({
                    baseUsd: uint64(_envUint("MINER_BOND_USDC", 1e6, 64)),
                    additionalUsd: uint64(_envUint("MINER_BOND_ADDITIONAL_USDC", 1e5, 64)),
                    bulkUsd: uint64(_envUint("MINER_BOND_BULK_USDC", 1e5, 64)), // no volume discount
                    fullPriceIntents: uint32(_envUint("MINER_BOND_FULL_PRICE_INTENTS", 9, 32)),
                    releaseDelay: uint32(_envUint("BOND_RELEASE_DELAY_SECONDS", 2 days, 32))
                })
            );
        IntentRegistryFacet(d)
            .setEntityBonds(
                uint64(_envUint("ADAPTER_BOND_USDC", 1e6, 64)), uint64(_envUint("CONTRIBUTOR_BOND_USDC", 1e6, 64))
            );
        IntentCatalogFacet(d)
            .setIntentProposalParams(
                uint64(_envUint("INTENT_PROPOSAL_BOND_USDC", 1e6, 64)),
                vm.envOr("INTENT_PROPOSAL_KEEP_ON_REJECT", false)
            );
        IntentCatalogFacet(d).setRegisterIntentUsd(uint64(_envUint("INTENT_REGISTER_BOND_USDC", 1e6, 64)));
        console.log("Bonds set (MinerRegistryFacet.minerBondParams, IntentRegistryFacet.entityBonds)");

        // Demand tiers (whitepaper 7.5, decision 12): the mechanism stays, every multiplier 1x at launch.
        PricingFacet(d)
            .setDemandTiers(
                _tiers("DEMAND_TIER_THRESHOLDS", [uint256(1000), 10000, 100000, 1000000]),
                _tiers("DEMAND_TIER_MULTIPLIERS_BPS", [uint256(10000), 10000, 10000, 10000])
            );

        // The most one root may charge an agent, and all agents together: a
        // leaf no proof opens is bounded only by these (a stolen node key).
        uint256 limit = _liveEnvUint("AGENT_CHARGE_LIMIT_USDC", 0, testChain);
        uint256 cap = _liveEnvUint("LEDGER_CHARGE_CAP_USDC", 0, testChain);
        require(testChain || (limit > 0 && cap > 0), "live chain: the charge limit and cap must not be 0");
        if (limit > 0) LedgerFacet(d).setDefaultChargeLimit(limit);
        if (cap > 0) LedgerFacet(d).setLedgerChargeCap(cap);
        console.log("Charge limit and cap per root (micro-USDC):", limit, cap);

        // Block pacing (audit D-C06): at most half the node's 8 h block. The
        // veto window after it: at most 15 spacings (LibLedger.requireRingFits).
        uint256 spacing = _blockSpacing(testChain);
        if (spacing > 0) SettlementFacet(d).setMinBlockSpacing(spacing);
        uint256 delay = _envUint("ENTITLEMENT_ACTIVATION_DELAY", testChain ? 0 : 12 hours, 64);
        if (delay > 0) EntitlementFacet(d).setEntitlementActivationDelay(uint64(delay));
        console.log("Block spacing and activation delay (s):", spacing, delay);

        // The node key's gas refund (LibGasRefund): the most gas price it
        // pays back, and the overhead (0 = the contract's 36,000).
        uint256 refundPrice = _liveEnvUint("GAS_REFUND_MAX_PRICE_WEI", 0, testChain);
        if (refundPrice > 0) WalletFacet(payable(d)).setGasRefundMaxPrice(refundPrice);
        uint256 overhead = _envUint("GAS_REFUND_OVERHEAD", 0, 256);
        if (overhead > 0) WalletFacet(payable(d)).setGasRefundOverhead(overhead);
        console.log("Gas refund max price (wei):", refundPrice);
    }

    /// Four values from a comma-separated env list, or `def`.
    function _tiers(string memory name, uint256[4] memory def) internal view returns (uint256[4] memory t) {
        uint256[] memory d = new uint256[](4);
        for (uint256 i; i < 4; i++) {
            d[i] = def[i];
        }
        uint256[] memory v = vm.envOr(name, ",", d);
        require(v.length == 4, string.concat(name, " needs 4 values"));
        for (uint256 i; i < 4; i++) {
            t[i] = v[i];
        }
    }

    /// The protocol params from env: the genesis values (= beta 3), but 500k
    /// for the job callback (a callback storing 4 new slots at Glamsterdam pricing).
    function _protocolParams() internal view returns (LibParams.Params memory p) {
        p = LibParams.defaults();
        p.withdrawBlocks = uint32(_envUint("WITHDRAW_BLOCKS", p.withdrawBlocks, 32));
        p.withdrawFallback = uint32(_envUint("WITHDRAW_FALLBACK_SECONDS", p.withdrawFallback, 32));
        p.jobCancelDelay = uint32(_envUint("JOB_CANCEL_DELAY_SECONDS", p.jobCancelDelay, 32));
        p.jobCallbackGas = uint32(_envUint("JOB_CALLBACK_GAS", 500_000, 32));
        p.unbondPeriod = uint32(_envUint("UNBOND_PERIOD_SECONDS", p.unbondPeriod, 32));
        p.minerMinPriceUsdc = uint64(_envUint("MINER_MIN_PRICE_USDC", 1000, 64)); // 0.001 USDC (decision 4)
        p.validatorMinStakeUsd = uint64(_envUint("VALIDATOR_MIN_STAKE_USD", p.validatorMinStakeUsd, 64));
        p.validatorBps = uint16(_envUint("VALIDATOR_BPS", p.validatorBps, 16));
        p.evaluatorBps = uint16(_envUint("EVALUATOR_BPS", p.evaluatorBps, 16));
        p.adapterBps = uint16(_envUint("ADAPTER_BPS", p.adapterBps, 16));
    }

    /// An env value or `def`, refused if wider than `bits` (a cast would wrap it).
    /// A value a live chain must be given; `def` only on the test chains.
    function _liveEnvUint(string memory name, uint256 def, bool testChain) internal view returns (uint256) {
        require(testChain || vm.envExists(name), string.concat("live chain: set ", name));
        return _envUint(name, def, 256);
    }

    function _envUint(string memory name, uint256 def, uint256 bits) internal view returns (uint256 v) {
        v = vm.envOr(name, def);
        require(v >> bits == 0, string.concat(name, " is too large"));
    }

    /// Least time between blocks: 6 h by default off the test chains, off on them.
    function _blockSpacing(bool testChain) internal view returns (uint256) {
        return vm.envOr("BLOCK_MIN_SPACING_SECONDS", testChain ? 0 : uint256(6 hours)); // half a 12 h epoch
    }

    /// A live chain needs the guardian, the only halt for a root whose leaf
    /// file is missing, and a least spacing: the cap and limits are per root.
    function _requireLedgerSafety(bool testChain, address guardian, uint256 spacing) internal pure {
        require(testChain || guardian != address(0), "live chain: set LEDGER_GUARDIAN to the watcher's key");
        require(testChain || spacing > 0, "live chain: BLOCK_MIN_SPACING_SECONDS must not be 0");
    }

    // ── Deploy all facets and build the cut array in stages to avoid stack-too-deep ──
    //
    // Audit F-04: the legacy bridge (CrossChain, Subnet), signer, gas, reward and
    // diamond-as-ERC20 facets are not installed. They are out of launch scope
    // (Ethereum only, one validator) and each carried a live hole. See
    // tests/DeployProdFacets.t.sol.

    function _deployDiamond(IDiamondCut.FacetCut[] memory cuts, address owner, bytes memory initData)
        internal
        returns (address)
    {
        return new AtomicDiamondDeploy(cuts, owner, initData).diamond();
    }

    function _deployFacetsAndBuildCuts() internal returns (IDiamondCut.FacetCut[] memory) {
        IDiamondCut.FacetCut[] memory allCuts = new IDiamondCut.FacetCut[](18);
        allCuts[0] = _toCut(address(new DiamondLoupeFacet()), getDiamondLoupeSelectors());
        allCuts[1] = _toCut(address(new AdminFacet()), getAdminSelectors());
        allCuts[2] = _toCut(address(new EntitlementFacet()), FacetSelectors.getEntitlementSelectors());
        allCuts[3] = _toCut(address(new ViewFacet()), getViewSelectors());
        {
            MinerRegistryFacet minerRegistry = new MinerRegistryFacet();
            allCuts[4] = _toCut(address(minerRegistry), getMinerRegistrySelectors());
        }
        {
            IntentRegistryFacet intentRegistry = new IntentRegistryFacet();
            allCuts[5] = _toCut(address(intentRegistry), getIntentRegistrySelectors());
        }
        allCuts[6] = _toCut(address(new LedgerFacet()), FacetSelectors.getLedgerSelectors());
        {
            SettlementFacet settlement = new SettlementFacet();
            allCuts[7] = _toCut(address(settlement), FacetSelectors.getSettlementSelectors());
        }
        {
            WebSocketFacet wsf = new WebSocketFacet();
            allCuts[8] = _toCut(address(wsf), getWebSocketSelectors());
        }
        {
            TreasuryFacet treasury = new TreasuryFacet();
            allCuts[9] = _toCut(address(treasury), getTreasurySelectors());
        }
        {
            JobFacet job = new JobFacet();
            allCuts[10] = _toCut(address(job), FacetSelectors.getJobSelectors());
        }
        {
            WalletFacet wallet = new WalletFacet();
            allCuts[11] = _toCut(address(wallet), getWalletSelectors());
        }
        {
            ValidatorRegistryFacet validatorRegistry = new ValidatorRegistryFacet();
            allCuts[12] = _toCut(address(validatorRegistry), FacetSelectors.getValidatorRegistrySelectors());
        }
        {
            IntentCatalogFacet intentCatalog = new IntentCatalogFacet();
            allCuts[13] = _toCut(address(intentCatalog), FacetSelectors.getIntentCatalogSelectors());
        }
        allCuts[14] = _toCut(address(new RevenueFacet()), FacetSelectors.getRevenueSelectors());
        allCuts[15] = _toCut(address(new LedgerChallengeFacet()), FacetSelectors.getLedgerChallengeSelectors());
        // Off until the owner sets an attester (setBondAttester).
        allCuts[16] = _toCut(address(new EscrowBondFacet()), FacetSelectors.getEscrowBondSelectors());
        allCuts[17] = _toCut(address(new MinerLifecycleFacet()), FacetSelectors.getMinerLifecycleSelectors());

        return allCuts;
    }

    // ─── Selector helpers ─────────────────────────────────────────────────────

    // getSettlementSelectors/getJobSelectors/getValidatorRegistrySelectors
    // moved to FacetSelectors.sol, shared with DeployLocal.s.sol and
    // UpgradeToValidatorRegistry.s.sol (audit 2026-09-11).

    /// The blacklist: the node reads isBlacklisted when it predicts what an
    /// epoch collects.
    function getWebSocketSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](3);
        s[0] = WebSocketFacet.blacklistWallet.selector;
        s[1] = WebSocketFacet.isBlacklisted.selector;
        s[2] = WebSocketFacet.unblacklistWallet.selector;
        return s;
    }

    function getTreasurySelectors() internal pure returns (bytes4[] memory) {
        // Audit 2026-08-03 MF-09: owner-gated recovery of value the diamond holds
        // but owes to nobody, bounded so it can never take agent escrow, funded
        // job budgets, or unclaimed miner rewards.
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

    /// The Gas Subsidy Pool, and the gas-reserve view the node reads. Not
    /// fundGasReserve (one-way: the reserve could never be withdrawn, audit F-07)
    /// nor reimburseGas / setGasUsdcRate (the legacy bridge's refund, whose
    /// USDC path spent escrow without debiting it, audit F-04).
    function getWalletSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](8);
        s[0] = WalletFacet.gasReserveBalance.selector;
        s[1] = WalletFacet.fundGasSubsidyPool.selector;
        s[2] = WalletFacet.gasSubsidyPoolBalance.selector;
        s[3] = WalletFacet.reimburseFromSubsidy.selector;
        // Automatic refunds of the node key's protocol transactions (LibGasRefund).
        s[4] = WalletFacet.setGasRefundMaxPrice.selector;
        s[5] = WalletFacet.gasRefundMaxPrice.selector;
        s[6] = WalletFacet.setGasRefundOverhead.selector;
        s[7] = WalletFacet.gasRefundOverhead.selector;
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

    function getViewSelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](22);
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
        // Audit 2026-08-06. These were declared on ViewFacet and never cut,
        // so they reverted "Diamond: Function does not exist" on every
        // DeployProd deployment. Verified on-chain before this fix.
        //
        // supportsInterface is the serious one: EIP-2535 requires a diamond to
        // answer ERC-165, and that is how explorers, wallets and integrators
        // detect what the contract is. Without it the diamond is
        // non-conformant.
        //
        // jobBasePrice is a plain config getter. owner() is AdminFacet's.
        //
        // jobCount is deliberately absent here — ViewFacet declares it too, but
        // it is cut from JobFacet and a selector may only be registered once.
        s[20] = ViewFacet.supportsInterface.selector;
        s[21] = ViewFacet.jobBasePrice.selector;
        return s;
    }

    function getMinerRegistrySelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](38);
        s[0] = MinerRegistryFacet.registerMiner.selector;
        // The USD-fixed bond (LibMinerBond).
        s[16] = MinerRegistryFacet.setMinerBondParams.selector;
        s[17] = MinerRegistryFacet.minerBondParams.selector;
        s[18] = MinerRegistryFacet.quoteMinerBond.selector;
        s[19] = MinerRegistryFacet.minerBond.selector;
        s[20] = MinerRegistryFacet.releasedMinerBond.selector;
        s[21] = MinerRegistryFacet.withdrawMinerBond.selector;
        // EIP-712 relayed twins of register/deregister -- the signer owns
        // the record, the sender only pays gas. See LibMetaTx.
        s[14] = MinerRegistryFacet.registerMinerFor.selector;
        s[15] = MinerRegistryFacet.deregisterMinerFor.selector;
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
        // Audit 2026-08-06. Both were absent, so the facet was deployed with two
        // of its fifteen external functions unreachable through the diamond —
        // calling either returns "Diamond: Function does not exist".
        //
        // updateMiner is the one that matters: it is how a miner changes its
        // YAML, price or declared intents. Without it the only route is
        // deregister + re-register, which mints a new registrationId and
        // therefore a new settlement key, orphaning the old one's unclaimed
        // earnings.
        s[11] = MinerRegistryFacet.updateMiner.selector;
        s[12] = MinerRegistryFacet.getIntentDescription.selector;
        // MIN_PRICE_USDC is the protocol floor a miner's min_price_usdc is
        // checked against; integrators need to read it. ENTITY_MINER is
        // declared here too but cut from IntentRegistryFacet — a selector may
        // only be registered once.
        s[13] = bytes4(keccak256("MIN_PRICE_USDC()"));
        s[22] = MinerRegistryFacet.updateMinerFor.selector;
        // Collector approvals and the migration import (LibRegistrationAuth).
        s[23] = MinerRegistryFacet.setRegistrationApprover.selector;
        s[24] = MinerRegistryFacet.registrationApprover.selector;
        s[25] = MinerRegistryFacet.importMiners.selector;
        s[26] = MinerRegistryFacet.closeMigration.selector;
        s[27] = MinerRegistryFacet.migrationOpen.selector;
        s[28] = MinerRegistryFacet.minerBondOf.selector;
        // The intent catalog's prefixes (LibIntentCatalog); intents with specs
        // and proposals are IntentCatalogFacet (FacetSelectors).
        s[29] = MinerRegistryFacet.getPrefixes.selector;
        s[30] = MinerRegistryFacet.prefixKind.selector;
        s[31] = MinerRegistryFacet.intentKind.selector;
        s[32] = MinerRegistryFacet.addPrefix.selector;
        s[33] = MinerRegistryFacet.addPrefixes.selector;
        s[34] = MinerRegistryFacet.removePrefix.selector;
        s[35] = MinerRegistryFacet.setIntentKinds.selector;
        s[36] = MinerRegistryFacet.requalifyMiner.selector;
        s[37] = MinerRegistryFacet.disableRegistrationApprovals.selector;
        return s;
    }

    /// @notice Returns the 10 non-overlapping selectors for IntentRegistryFacet.
    /// Miner registry functions live in MinerRegistryFacet to avoid selector collisions.
    function getIntentRegistrySelectors() internal pure returns (bytes4[] memory) {
        bytes4[] memory s = new bytes4[](23);
        s[0] = IntentRegistryFacet.registerCollector.selector;
        // USD-fixed adapter and contributor bonds (LibMinerBond).
        s[18] = IntentRegistryFacet.bondContributor.selector;
        s[19] = IntentRegistryFacet.unbondContributor.selector;
        s[20] = IntentRegistryFacet.contributorBond.selector;
        s[21] = IntentRegistryFacet.setEntityBonds.selector;
        s[22] = IntentRegistryFacet.entityBonds.selector;
        // EIP-712 relayed twins. metaTxNonce is declared ONLY on this facet --
        // both registries would otherwise share a selector, and a diamond
        // rejects duplicates. Both read the same sigNonces storage, so this one
        // answers for miner registration too.
        s[14] = IntentRegistryFacet.registerWasmFor.selector;
        s[15] = IntentRegistryFacet.deregisterEntityFor.selector;
        s[16] = IntentRegistryFacet.metaTxNonce.selector;
        s[1] = IntentRegistryFacet.registerWasm.selector;
        s[2] = IntentRegistryFacet.deregisterEntity.selector;
        s[3] = IntentRegistryFacet.getEntity.selector;
        s[4] = IntentRegistryFacet.entityCount.selector;
        s[5] = IntentRegistryFacet.getDeregisteredIdCount.selector;
        s[6] = IntentRegistryFacet.getDeregisteredIdAtIndex.selector;
        s[7] = IntentRegistryFacet.getEntitiesForIntent.selector;
        s[8] = IntentRegistryFacet.getCollector.selector;
        s[9] = IntentRegistryFacet.getWasm.selector;
        // Public constants. Callers need these to pass the right entityType to
        // entityCount/getDeregisteredIdCount instead of hardcoding 0/1/2.
        s[10] = bytes4(keccak256("ENTITY_MINER()"));
        s[11] = bytes4(keccak256("ENTITY_COLLECTOR()"));
        s[12] = bytes4(keccak256("ENTITY_WASM_AUTHOR()"));
        s[13] = IntentRegistryFacet.registerCollectorApproved.selector;
        s[17] = IntentRegistryFacet.registerBackupWasm.selector;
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
