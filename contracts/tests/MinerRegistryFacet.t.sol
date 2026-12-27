// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "../evm/facets/MinerRegistryFacet.sol";
import "../script/FacetSelectors.sol";
import "../evm/facets/AdminFacet.sol";
import "../evm/facets/core/Diamond.sol";
import "../evm/facets/core/DiamondLoupeFacet.sol";
import "../evm/interfaces/diamond/IDiamondCut.sol";
import "../evm/libraries/GenesisIntents.sol";
import "../evm/libraries/LibIntentCatalog.sol";
import "../script/RegisterIntentCatalog.s.sol";

/**
 * @title MinerRegistryFacetTest
 * @notice Tests for on-chain miner registration and the intent catalog
 * (prefixes, intents with specs, proposals).
 *
 * Test cases derived from whitepaper §4.1 (Miner YAML Registration),
 * §7.5 (Signal Pricing), and CTO directives (UPPERCASE intents, naming).
 */
contract MinerRegistryFacetTest is Test {
    address internal diamond;
    MinerRegistryFacet internal facet;
    IntentCatalogFacet internal catalog; // same diamond: intents with specs and proposals

    address internal miner1 = address(0x1111);
    address internal miner2 = address(0x2222);
    address internal feeAddr1 = address(0xFEE1);
    address internal feeAddr2 = address(0xFEE2);

    bytes32 internal constant YAML_HASH_1 =
        keccak256("ipfs://QmSomeHash1");
    bytes32 internal constant YAML_HASH_2 =
        keccak256("ipfs://QmSomeHash2");

    uint8 internal constant DET = 1;
    uint8 internal constant HYB = 2;
    uint8 internal constant JUD = 3;

    string[] internal intentsSingle = ["CHAT_COMPLETION"];
    string[] internal intentsMulti = ["LANGUAGE_GENERATION", "CHAT_COMPLETION", "TEXT_GENERATION"];

    function setUp() public {
        diamond = _deployDiamond();
        facet = MinerRegistryFacet(diamond);
        catalog = IntentCatalogFacet(diamond);

        // The fixture catalog (address(this) is an owner): a few prefixes, one
        // per kind, and judgment intents under them. addPrefixes flips
        // canonicalIntentsSeeded, so every registration test below runs with
        // subset enforcement active.
        string[] memory prefixes = new string[](5);
        uint8[] memory kinds = new uint8[](5);
        (prefixes[0], kinds[0]) = ("CHAT", JUD);
        (prefixes[1], kinds[1]) = ("TEXT", JUD);
        (prefixes[2], kinds[2]) = ("LANGUAGE", JUD);
        (prefixes[3], kinds[3]) = ("FX_NOW", DET);
        (prefixes[4], kinds[4]) = ("EMAIL_SECURITY", HYB);
        facet.addPrefixes(prefixes, kinds);

        string[] memory descs = new string[](3);
        (descs[0], descs[1], descs[2]) = ("Language generation.", "Chat completion.", "Text generation.");
        catalog.addIntents(intentsMulti, descs, new LibIntentCatalog.Spec[](3));

        facet.closeMigration(); // registration waits for it (audit D-R01)
    }

    /// D-R01: registration and updates wait for the migration to close. While
    /// it is open, a copy of a source miner's YAML could take the id its import
    /// needs and the node identity its owner holds.
    function test_registrationWaitsForTheMigration() public {
        MinerRegistryFacet fresh = MinerRegistryFacet(_deployDiamond());
        assertTrue(fresh.migrationOpen(), "a new diamond starts with the migration open");
        string[] memory intents = new string[](1);
        intents[0] = "CRYPTO_PRICE";
        vm.expectRevert(bytes("registration opens when the migration closes"));
        fresh.registerMiner("ipfs://m", bytes32(uint256(1)), address(0xFEE), 10_000, intents);
        vm.expectRevert(bytes("registration opens when the migration closes"));
        fresh.updateMiner(1, "ipfs://m", bytes32(uint256(2)), address(0xFEE), 10_000, intents);

        fresh.closeMigration();
        uint256 id = fresh.registerMiner("ipfs://m", bytes32(uint256(1)), address(0xFEE), 10_000, intents);
        assertEq(id, 1, "open once the migration closes");
    }

    function _deployDiamond() internal returns (address) {
        DiamondLoupeFacet loupe = new DiamondLoupeFacet();
        AdminFacet admin = new AdminFacet();
        MinerRegistryFacet mrFacet = new MinerRegistryFacet();

        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](4);

        bytes4[] memory loupeSelectors = new bytes4[](4);
        loupeSelectors[0] = DiamondLoupeFacet.facets.selector;
        loupeSelectors[1] = DiamondLoupeFacet.facetFunctionSelectors.selector;
        loupeSelectors[2] = DiamondLoupeFacet.facetAddresses.selector;
        loupeSelectors[3] = DiamondLoupeFacet.facetAddress.selector;
        cuts[0] = IDiamondCut.FacetCut({
            facetAddress: address(loupe),
            action: IDiamondCut.FacetCutAction.Add,
            functionSelectors: loupeSelectors
        });

        bytes4[] memory adminSelectors = new bytes4[](11);
        adminSelectors[0]  = AdminFacet.initializeDiamond.selector;
        adminSelectors[1]  = AdminFacet.owner.selector;
        adminSelectors[2]  = AdminFacet.pendingOwner.selector;
        adminSelectors[3]  = AdminFacet.transferOwnership.selector;
        adminSelectors[4]  = AdminFacet.acceptOwnership.selector;
        adminSelectors[5]  = AdminFacet.setEntryFees.selector;
        adminSelectors[6]  = AdminFacet.setStartChain.selector;
        adminSelectors[7]  = AdminFacet.setChainType.selector;
        adminSelectors[8]  = AdminFacet.setDistributionContract.selector;
        adminSelectors[9]  = AdminFacet.setPriceMapping.selector;
        adminSelectors[10] = AdminFacet.diamondCut.selector;
        cuts[1] = IDiamondCut.FacetCut({
            facetAddress: address(admin),
            action: IDiamondCut.FacetCutAction.Add,
            functionSelectors: adminSelectors
        });

        bytes4[] memory mrSelectors = new bytes4[](23);
        mrSelectors[0] = MinerRegistryFacet.registerMiner.selector;
        mrSelectors[1] = MinerRegistryFacet.deregisterMiner.selector;
        mrSelectors[2] = MinerRegistryFacet.getMiner.selector;
        mrSelectors[3] = MinerRegistryFacet.minerCount.selector;
        mrSelectors[4] = MinerRegistryFacet.getDeregisteredIdCount.selector;
        mrSelectors[5] = MinerRegistryFacet.getDeregisteredIdAtIndex.selector;
        mrSelectors[6] = MinerRegistryFacet.getCanonicalIntents.selector;
        mrSelectors[7] = MinerRegistryFacet.updateMiner.selector;
        mrSelectors[8] = MinerRegistryFacet.isCanonicalIntent.selector;
        mrSelectors[9] = MinerRegistryFacet.canonicalIntentCount.selector;
        mrSelectors[10] = MinerRegistryFacet.removeIntent.selector;
        mrSelectors[11] = MinerRegistryFacet.getCanonicalIntentsWithDescriptions.selector;
        mrSelectors[12] = MinerRegistryFacet.getIntentDescription.selector;
        mrSelectors[13] = MinerRegistryFacet.closeMigration.selector;
        mrSelectors[14] = MinerRegistryFacet.migrationOpen.selector;
        mrSelectors[15] = MinerRegistryFacet.getPrefixes.selector;
        mrSelectors[16] = MinerRegistryFacet.prefixKind.selector;
        mrSelectors[17] = MinerRegistryFacet.intentKind.selector;
        mrSelectors[18] = MinerRegistryFacet.addPrefix.selector;
        mrSelectors[19] = MinerRegistryFacet.addPrefixes.selector;
        mrSelectors[20] = MinerRegistryFacet.removePrefix.selector;
        mrSelectors[21] = MinerRegistryFacet.setIntentKinds.selector;
        mrSelectors[22] = MinerRegistryFacet.requalifyMiner.selector;
        cuts[2] = IDiamondCut.FacetCut({
            facetAddress: address(mrFacet),
            action: IDiamondCut.FacetCutAction.Add,
            functionSelectors: mrSelectors
        });

        Diamond.DiamondArgs memory args = Diamond.DiamondArgs({ owner: address(this) });
        cuts[3] = IDiamondCut.FacetCut(address(new IntentCatalogFacet()), IDiamondCut.FacetCutAction.Add, FacetSelectors.getIntentCatalogSelectors());
        address d = address(new Diamond(cuts, args));

        AdminFacet(d).initializeDiamond(
            "ETH", 1, "Telegraph", "MSG", address(0), 1 ether
        );

        return d;
    }

    // ── requalifyMiner ─────────────────────────────────────────────────

    event MinerRequalified(uint256 indexed registrationId, address indexed miner, string intent);

    function test_requalifyMiner_ownerEmitsEvent() public {
        uint256 id = _register2();
        vm.expectEmit(true, true, false, true, diamond);
        emit MinerRequalified(id, miner2, "CHAT_COMPLETION");
        vm.prank(miner2);
        facet.requalifyMiner(id, "CHAT_COMPLETION");
    }

    function test_requalifyMiner_notOwnerReverts() public {
        uint256 id = _register2();
        vm.expectRevert(bytes("MinerRegistryFacet: not the owner"));
        vm.prank(miner1);
        facet.requalifyMiner(id, "CHAT_COMPLETION");
    }

    function test_requalifyMiner_unknownRegistrationReverts() public {
        vm.expectRevert(bytes("MinerRegistryFacet: not the owner"));
        vm.prank(miner1);
        facet.requalifyMiner(999, "CHAT_COMPLETION");
    }

    function test_requalifyMiner_inactiveReverts() public {
        uint256 id = _register2();
        vm.prank(miner2);
        facet.deregisterMiner(id);
        vm.expectRevert(bytes("MinerRegistryFacet: registration not active"));
        vm.prank(miner2);
        facet.requalifyMiner(id, "CHAT_COMPLETION");
    }

    function test_requalifyMiner_undeclaredIntentReverts() public {
        uint256 id = _register1(); // declares CHAT_COMPLETION only
        vm.expectRevert(bytes("MinerRegistryFacet: intent not declared"));
        vm.prank(miner1);
        facet.requalifyMiner(id, "TEXT_GENERATION");
    }

    // ── helpers ────────────────────────────────────────────────────────

    function _register1() internal returns (uint256) {
        vm.prank(miner1);
        return facet.registerMiner("ipfs://QmSomeHash1", YAML_HASH_1, feeAddr1, 10_000, intentsSingle);
    }

    function _register2() internal returns (uint256) {
        vm.prank(miner2);
        return facet.registerMiner("ipfs://QmSomeHash2", YAML_HASH_2, feeAddr2, 50_000, intentsMulti);
    }

    /// No spec: what a judgment intent takes.
    function _none() internal pure returns (LibIntentCatalog.Spec memory s) {}

    /// A deterministic spec, FX_NOW_EUR style.
    function _fxSpec(string memory key) internal pure returns (LibIntentCatalog.Spec memory s) {
        s.comparatorCode = 2;
        s.toleranceBps = 50;
        s.scale = 10_000;
        s.questionKeys = new string[](1);
        s.questionKeys[0] = key;
        s.questionTemplate = "What is the current USD/{key} mid-market exchange rate?";
        s.label = "FX mid-market rate";
        s.truthParams = "{}";
    }

    /// A hybrid spec: a deterministic one plus fusion.
    function _hybridSpec() internal pure returns (LibIntentCatalog.Spec memory s) {
        s = _fxSpec("SPF");
        s.comparatorCode = 3;
        s.toleranceBps = 0;
        s.scale = 1;
        s.fusion = '{"mode":0,"pass":7000,"low":3000,"floor":1000,"span":5000}';
    }

    // ── registerMiner — whitepaper §4.1 ────────────────────────────────

    function test_Register_EmitsEvent() public {
        vm.prank(miner1);
        vm.expectEmit(true, true, false, true);
        emit MinerRegistryFacet.MinerRegistered(
            1, miner1, "ipfs://QmSomeHash1", YAML_HASH_1, feeAddr1, 10_000, intentsSingle
        );
        uint256 id = facet.registerMiner("ipfs://QmSomeHash1", YAML_HASH_1, feeAddr1, 10_000, intentsSingle);
        assertEq(id, 1);
    }

    function test_Register_StoresRecord() public {
        uint256 id = _register1();

        (
            address miner,
            string memory url,
            bytes32 hash,
            bool active,
            bytes32 intentId,
            address feeAddress,
            uint256 minPriceUsdc,
            string[] memory supportedIntents
        ) = facet.getMiner(id);

        assertEq(miner, miner1);
        assertEq(url, "ipfs://QmSomeHash1");
        assertEq(hash, YAML_HASH_1);
        assertTrue(active);
        assertEq(feeAddress, feeAddr1);
        assertEq(minPriceUsdc, 10_000);
        assertEq(supportedIntents.length, 1);
        assertEq(supportedIntents[0], "CHAT_COMPLETION");
        assertNotEq(intentId, bytes32(0));
    }

    function test_Register_ComputesIntentId() public {
        vm.prank(miner1);
        uint256 id = facet.registerMiner("ipfs://QmSomeHash1", YAML_HASH_1, feeAddr1, 10_000, intentsSingle);

        (,,,, bytes32 intentId,,,)  = facet.getMiner(id);

        bytes32 expected = keccak256(abi.encodePacked(miner1, YAML_HASH_1, block.number));
        assertEq(intentId, expected);
    }

    function test_Register_RejectsDuplicateIntentId() public {
        vm.prank(miner1);
        facet.registerMiner("ipfs://QmSomeHash1", YAML_HASH_1, feeAddr1, 10_000, intentsSingle);

        vm.prank(miner1);
        vm.expectRevert("MinerRegistryFacet: duplicate intentId");
        facet.registerMiner("ipfs://QmSomeHash1", YAML_HASH_1, feeAddr1, 10_000, intentsSingle);
    }

    /// The record packs minPriceUsdc into 96 bits beside feeAddress.
    function test_Register_PriceFitsItsPackedField() public {
        vm.prank(miner1);
        vm.expectRevert("MinerRegistryFacet: price too high");
        facet.registerMiner("ipfs://QmSomeHash1", YAML_HASH_1, feeAddr1, 1_000_001, intentsSingle);

        vm.prank(miner1);
        uint256 id = facet.registerMiner("ipfs://QmSomeHash1", YAML_HASH_1, feeAddr1, 1_000_000, intentsSingle);
        (address m,,, bool active,, address fee, uint256 price,) = facet.getMiner(id);
        assertEq(price, 1_000_000);
        assertEq(fee, feeAddr1, "the price does not spill into the fee address");
        assertEq(m, miner1);
        assertTrue(active);
    }

    function test_Register_MonotonicCounter() public {
        uint256 id1 = _register1();
        uint256 id2 = _register2();

        assertEq(id1, 1);
        assertEq(id2, 2);
        assertEq(facet.minerCount(), 2);
    }

    function test_Register_RejectsEmptyURL() public {
        vm.prank(miner1);
        vm.expectRevert("MinerRegistryFacet: empty URL");
        facet.registerMiner("", YAML_HASH_1, feeAddr1, 10_000, intentsSingle);
    }

    function test_Register_RejectsZeroHash() public {
        vm.prank(miner1);
        vm.expectRevert("MinerRegistryFacet: empty hash");
        facet.registerMiner("ipfs://QmX", bytes32(0), feeAddr1, 10_000, intentsSingle);
    }

    function test_Register_RejectsZeroFeeAddress() public {
        vm.prank(miner1);
        vm.expectRevert("MinerRegistryFacet: zero fee address");
        facet.registerMiner("ipfs://QmX", YAML_HASH_1, address(0), 10_000, intentsSingle);
    }

    function test_Register_RejectsBelowMinFloor() public {
        vm.prank(miner1);
        vm.expectRevert("MinerRegistryFacet: below min floor");
        facet.registerMiner("ipfs://QmX", YAML_HASH_1, feeAddr1, 9999, intentsSingle);
    }

    function test_Register_AcceptsExactMinFloor() public {
        vm.prank(miner1);
        uint256 id = facet.registerMiner("ipfs://QmX", YAML_HASH_1, feeAddr1, 10_000, intentsSingle);
        assertEq(id, 1);
    }

    function test_Register_RejectsEmptyIntents() public {
        vm.prank(miner1);
        string[] memory emptyIntents = new string[](0);
        vm.expectRevert("MinerRegistryFacet: no intents");
        facet.registerMiner("ipfs://QmX", YAML_HASH_1, feeAddr1, 10_000, emptyIntents);
    }

    /// A prefix names a family; no miner answers it.
    function test_Register_RejectsPrefix() public {
        string[] memory prefixOnly = new string[](1);
        prefixOnly[0] = "FX_NOW";
        vm.prank(miner1);
        vm.expectRevert("MinerRegistryFacet: a prefix is not an intent");
        facet.registerMiner("ipfs://QmX", YAML_HASH_1, feeAddr1, 10_000, prefixOnly);
    }

    // ── deregisterMiner ────────────────────────────────────────────────

    function test_Deregister_EmitsEvent() public {
        uint256 id = _register1();

        vm.prank(miner1);
        vm.expectEmit(true, true, false, false);
        emit MinerRegistryFacet.MinerDeregistered(id, miner1);
        facet.deregisterMiner(id);
    }

    function test_Deregister_SetsInactive() public {
        uint256 id = _register1();

        vm.prank(miner1);
        facet.deregisterMiner(id);

        (,,, bool active,,,,)= facet.getMiner(id);
        assertFalse(active);
    }

    function test_Deregister_AppendsToIndex() public {
        uint256 id1 = _register1();
        uint256 id2 = _register2();

        assertEq(facet.getDeregisteredIdCount(), 0);

        vm.prank(miner1);
        facet.deregisterMiner(id1);
        assertEq(facet.getDeregisteredIdCount(), 1);
        assertEq(facet.getDeregisteredIdAtIndex(0), id1);

        vm.prank(miner2);
        facet.deregisterMiner(id2);
        assertEq(facet.getDeregisteredIdCount(), 2);
        assertEq(facet.getDeregisteredIdAtIndex(1), id2);
    }

    function test_Deregister_RevertsNotRegistrant() public {
        uint256 id = _register1();

        vm.prank(miner2);
        vm.expectRevert("MinerRegistryFacet: not the registrant");
        facet.deregisterMiner(id);
    }

    function test_Deregister_RevertsAlreadyDeregistered() public {
        uint256 id = _register1();

        vm.prank(miner1);
        facet.deregisterMiner(id);

        vm.prank(miner1);
        vm.expectRevert("MinerRegistryFacet: already deregistered");
        facet.deregisterMiner(id);
    }

    function test_Deregister_RevertsUnknownId() public {
        vm.expectRevert("MinerRegistryFacet: not found");
        facet.deregisterMiner(999);
    }

    function test_DeregisteredIndex_BoundsCheck() public {
        _register1();
        vm.expectRevert("MinerRegistryFacet: index out of bounds");
        facet.getDeregisteredIdAtIndex(0);
    }

    // ── updateMiner — rewrites the registration in place, same id ──────

    function test_UpdateMiner_InPlace() public {
        uint256 oldId = _register1();

        vm.prank(miner1);
        uint256 newId = facet.updateMiner(
            oldId, "ipfs://QmSomeHash2", YAML_HASH_2, feeAddr2, 50_000, intentsMulti
        );

        // Same id, no new one issued, nothing ended.
        assertEq(newId, oldId);
        assertEq(facet.minerCount(), 1);
        assertEq(facet.getDeregisteredIdCount(), 0);

        // The registration holds the updated fields and is active.
        (
            address miner,
            string memory url,
            bytes32 hash,
            bool active,
            ,
            address feeAddress,
            uint256 minPriceUsdc,
            string[] memory supportedIntents
        ) = facet.getMiner(newId);
        assertEq(miner, miner1);
        assertEq(url, "ipfs://QmSomeHash2");
        assertEq(hash, YAML_HASH_2);
        assertTrue(active);
        assertEq(feeAddress, feeAddr2);
        assertEq(minPriceUsdc, 50_000);
        assertEq(supportedIntents.length, 3);
    }

    function test_UpdateMiner_EmitsMinerUpdated() public {
        uint256 oldId = _register1();

        vm.prank(miner1);
        vm.expectEmit(true, true, true, false);
        emit MinerRegistryFacet.MinerUpdated(oldId, oldId, miner1);
        facet.updateMiner(oldId, "ipfs://QmSomeHash2", YAML_HASH_2, feeAddr2, 50_000, intentsMulti);
    }

    function test_UpdateMiner_RevertsNotRegistrant() public {
        uint256 oldId = _register1();

        vm.prank(miner2);
        vm.expectRevert("MinerRegistryFacet: not the registrant");
        facet.updateMiner(oldId, "ipfs://QmSomeHash2", YAML_HASH_2, feeAddr2, 50_000, intentsMulti);
    }

    function test_UpdateMiner_AtomicRevertKeepsOldActive() public {
        uint256 oldId = _register1();

        // Validation on the new YAML fails (below floor); the whole call reverts,
        // so the deregister of the old registration is rolled back too.
        vm.prank(miner1);
        vm.expectRevert("MinerRegistryFacet: below min floor");
        facet.updateMiner(oldId, "ipfs://QmSomeHash2", YAML_HASH_2, feeAddr2, 9999, intentsMulti);

        (,,, bool active,,,,) = facet.getMiner(oldId);
        assertTrue(active, "old registration must remain active after a reverted update");
    }

    // ── view ────────────────────────────────────────────────────────────

    function test_MinerCount_StartsZero() public view {
        assertEq(facet.minerCount(), 0);
    }

    function test_GetMiner_ReturnsAllFields() public {
        uint256 id = _register2();

        (
            address miner,
            string memory url,
            bytes32 hash,
            bool active,
            bytes32 intentId,
            address feeAddress,
            uint256 minPriceUsdc,
            string[] memory supportedIntents
        ) = facet.getMiner(id);

        assertEq(miner, miner2);
        assertEq(url, "ipfs://QmSomeHash2");
        assertEq(hash, YAML_HASH_2);
        assertTrue(active);
        assertNotEq(intentId, bytes32(0));
        assertEq(feeAddress, feeAddr2);
        assertEq(minPriceUsdc, 50_000);
        assertEq(supportedIntents.length, 3);
        assertEq(supportedIntents[0], "LANGUAGE_GENERATION");
        assertEq(supportedIntents[1], "CHAT_COMPLETION");
        assertEq(supportedIntents[2], "TEXT_GENERATION");
    }

    function test_GetMiner_ZeroAddressForUnknown() public view {
        (address miner,,,,,,,)= facet.getMiner(999);
        assertEq(miner, address(0));
    }

    // ── genesis: every name is a prefix with a kind ────────────────────

    /// kinds() pairs with list() by index, and every kind it sets is valid.
    /// Entries still 0 are names whose kind is not decided yet; the deploy
    /// scripts refuse to seed until missingKind() is "".
    function test_Genesis_KindsPairWithList() public pure {
        string[] memory names = GenesisIntents.list();
        uint8[] memory kinds = GenesisIntents.kinds();
        assertEq(kinds.length, names.length);
        for (uint256 i = 0; i < kinds.length; i++) {
            assertLe(kinds[i], JUD, "kind out of range");
        }
        assertEq(kinds[73], DET, "FX_NOW is deterministic");
        assertEq(names.length, 112);
        assertEq(GenesisIntents.descriptions().length, 112);
        assertEq(names[108], "CRYPTO_YIELD_RATE");
        for (uint256 i = 108; i < 112; i++) assertEq(kinds[i], DET, "the four added prefixes are deterministic");
    }

    function test_Genesis_NamesAllUppercase() public pure {
        string[] memory names = GenesisIntents.list();
        for (uint256 i = 0; i < names.length; i++) {
            bytes memory b = bytes(names[i]);
            for (uint256 j = 0; j < b.length; j++) {
                bytes1 ch = b[j];
                if (ch == "_") continue;
                // Digits are fine (B2B_IDENTITY_ENRICHMENT); lowercase is not.
                assertTrue((ch >= 0x41 && ch <= 0x5A) || (ch >= 0x30 && ch <= 0x39), "name not uppercase");
            }
        }
    }

    // ── prefixes ────────────────────────────────────────────────────────

    function test_Prefix_AddedWithKind() public view {
        (string[] memory prefixes, uint8[] memory kinds) = facet.getPrefixes();
        assertEq(prefixes.length, 5);
        assertEq(prefixes[3], "FX_NOW");
        assertEq(kinds[3], DET);
        assertEq(facet.prefixKind("EMAIL_SECURITY"), HYB);
        assertEq(facet.prefixKind("NOT_A_PREFIX"), 0);
    }

    function test_Prefix_EmitsPrefixAdded() public {
        vm.expectEmit(false, true, false, true);
        emit MinerRegistryFacet.PrefixAdded("WEATHER", JUD, address(this));
        facet.addPrefix("WEATHER", JUD);
    }

    function test_Prefix_RevertsDuplicate() public {
        vm.expectRevert("IntentCatalog: prefix exists");
        facet.addPrefix("FX_NOW", DET);
    }

    function test_Prefix_RevertsBadKind() public {
        vm.expectRevert("IntentCatalog: bad kind");
        facet.addPrefix("WEATHER", 0);
        vm.expectRevert("IntentCatalog: bad kind");
        facet.addPrefix("WEATHER", 4);
    }

    function test_Prefix_RevertsNonOwner() public {
        vm.prank(miner1);
        vm.expectRevert("not the owner");
        facet.addPrefix("WEATHER", JUD);
    }

    function test_Prefix_RevertsWhenNameIsAnIntent() public {
        vm.expectRevert("IntentCatalog: name is an intent");
        facet.addPrefix("CHAT_COMPLETION", JUD);
    }

    /// A new prefix under existing intents would change their kind.
    function test_Prefix_RevertsOverExistingIntents() public {
        catalog.addIntent("FX_NOW_EUR", "USD/EUR.", _fxSpec("EUR"));
        vm.expectRevert("IntentCatalog: intents already extend it");
        facet.addPrefix("FX", JUD);
    }

    /// GHSA-j9v3: prefix checks read a count, so a long intent list cannot
    /// push addPrefix past the gas cap.
    function test_Prefix_GasFlatOverALongCatalog() public {
        facet.addPrefix("BULK", JUD);
        for (uint256 i = 0; i < 400; i++) {
            catalog.addIntent(string.concat("BULK_", vm.toString(i)), "Bulk.", _none());
        }
        uint256 g = gasleft();
        facet.addPrefix("SPARE", JUD);
        assertLt(g - gasleft(), 150_000, "addPrefix does not scan the catalog");
        vm.expectRevert("IntentCatalog: prefix has intents");
        facet.removePrefix("BULK");
    }

    /// The count follows removals and the indexIntents backfill counts each intent once.
    function test_Prefix_CountFollowsRemovalAndBackfillOnce() public {
        facet.addPrefix("NEWP", JUD);
        catalog.addIntent("NEWP_ONE_A", "One.", _none());
        string[] memory one = new string[](1);
        one[0] = "NEWP_ONE_A";
        catalog.indexIntents(one);
        catalog.indexIntents(one);
        vm.expectRevert("IntentCatalog: intents already extend it");
        facet.addPrefix("NEWP_ONE", JUD);
        facet.removeIntent("NEWP_ONE_A");
        facet.addPrefix("NEWP_ONE", JUD);
        facet.removePrefix("NEWP_ONE");
        facet.removePrefix("NEWP");
    }

    /// GHSA-3c7q (Ahmad, 27 Dec): intent names are A-Z, 0-9 and _, at most 64 bytes.
    function test_IntentName_CharsetAndLength() public {
        vm.expectRevert("IntentCatalog: name is not A-Z 0-9 _");
        catalog.addIntent("CHAT_completion", "Chat.", _none());
        vm.expectRevert("IntentCatalog: name is not A-Z 0-9 _");
        catalog.addIntent(string(abi.encodePacked("CHAT_X", bytes1(0))), "Chat.", _none());
        string memory long = "CHAT_";
        while (bytes(long).length < 65) long = string.concat(long, "X");
        vm.expectRevert("IntentCatalog: name over 64 bytes");
        catalog.addIntent(long, "Chat.", _none());
        catalog.addIntent("CHAT_ABC_123", "Chat.", _none());
    }

    // ── setIntentKinds ──────────────────────────────────────────────────

    function _one(string memory intent, uint8 kind) internal pure returns (string[] memory i, uint8[] memory k) {
        i = new string[](1);
        k = new uint8[](1);
        (i[0], k[0]) = (intent, kind);
    }

    function _setKind(string memory intent, uint8 kind) internal {
        (string[] memory i, uint8[] memory k) = _one(intent, kind);
        facet.setIntentKinds(i, k);
    }

    function test_SetIntentKinds_RevertsNonOwner() public {
        (string[] memory i, uint8[] memory k) = _one("CHAT_COMPLETION", HYB);
        vm.prank(miner1);
        vm.expectRevert("not the owner");
        facet.setIntentKinds(i, k);
    }

    function test_SetIntentKinds_RevertsBadInput() public {
        (string[] memory i, uint8[] memory k) = _one("CHAT_UNKNOWN", HYB);
        vm.expectRevert("MinerRegistryFacet: intent not present");
        facet.setIntentKinds(i, k);
        (i, k) = _one("CHAT_COMPLETION", 0);
        vm.expectRevert("IntentCatalog: bad kind");
        facet.setIntentKinds(i, k);
        (i, k) = _one("CHAT_COMPLETION", 4);
        vm.expectRevert("IntentCatalog: bad kind");
        facet.setIntentKinds(i, k);
        vm.expectRevert("IntentCatalog: length mismatch");
        facet.setIntentKinds(i, new uint8[](0));
    }

    function test_SetIntentKinds_Emits() public {
        (string[] memory i, uint8[] memory k) = _one("CHAT_COMPLETION", HYB);
        vm.expectEmit(false, true, false, true);
        emit MinerRegistryFacet.IntentKindSet("CHAT_COMPLETION", JUD, HYB, address(this));
        facet.setIntentKinds(i, k);
    }

    /// Only the listed intent changes: its prefix and the other intents under
    /// it keep their kind.
    function test_SetIntentKinds_OnlyTheListedIntent() public {
        catalog.addIntent("CHAT_SUMMARY", "Summarise a chat.", _none());
        _setKind("CHAT_COMPLETION", DET);
        assertEq(facet.intentKind("CHAT_COMPLETION"), DET);
        assertEq(facet.intentKind("CHAT_SUMMARY"), JUD, "same prefix, not listed");
        assertEq(facet.prefixKind("CHAT"), JUD, "the prefix keeps its kind");
    }

    /// Many intents in one call; one already at its kind is skipped.
    function test_SetIntentKinds_BatchSkipsUnchanged() public {
        string[] memory i = new string[](3);
        uint8[] memory k = new uint8[](3);
        (i[0], k[0]) = ("CHAT_COMPLETION", HYB);
        (i[1], k[1]) = ("TEXT_GENERATION", DET);
        (i[2], k[2]) = ("LANGUAGE_GENERATION", JUD);
        vm.recordLogs();
        facet.setIntentKinds(i, k);
        assertEq(facet.intentKind("CHAT_COMPLETION"), HYB);
        assertEq(facet.intentKind("TEXT_GENERATION"), DET);
        assertEq(facet.intentKind("LANGUAGE_GENERATION"), JUD);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 n;
        for (uint256 j = 0; j < logs.length; j++) {
            if (logs[j].topics[0] == MinerRegistryFacet.IntentKindSet.selector) n++;
        }
        assertEq(n, 2, "the unchanged one emits nothing");
    }

    /// Judgment to hybrid: the intent takes the new kind with no spec, then
    /// addIntent gives it one that fits, and keeps the kind.
    function test_SetIntentKinds_JudgmentToHybridThenSpec() public {
        _setKind("CHAT_COMPLETION", HYB);
        assertEq(catalog.getIntentSpec("CHAT_COMPLETION").questionKeys.length, 0, "no spec until one is set");
        vm.expectRevert("IntentCatalog: a hybrid intent needs fusion");
        catalog.addIntent("CHAT_COMPLETION", "Chat completion.", _fxSpec("EUR"));
        catalog.addIntent("CHAT_COMPLETION", "Chat completion.", _hybridSpec());
        assertGt(bytes(catalog.getIntentSpec("CHAT_COMPLETION").fusion).length, 0);
        assertEq(facet.intentKind("CHAT_COMPLETION"), HYB, "addIntent keeps the intent's own kind");
    }

    /// A spec fits one kind: changing the kind clears it, also when changed back.
    function test_SetIntentKinds_ClearsTheSpec() public {
        catalog.addIntent("FX_NOW_EUR", "USD/EUR.", _fxSpec("EUR"));
        _setKind("FX_NOW_EUR", JUD);
        assertEq(facet.intentKind("FX_NOW_EUR"), JUD);
        assertEq(catalog.getIntentSpec("FX_NOW_EUR").questionKeys.length, 0);

        _setKind("FX_NOW_EUR", DET);
        assertEq(catalog.getIntentSpec("FX_NOW_EUR").questionKeys.length, 0, "the old spec does not come back");
        vm.expectRevert("IntentCatalog: zero scale");
        catalog.addIntent("FX_NOW_EUR", "USD/EUR.", _none());
        catalog.addIntent("FX_NOW_EUR", "USD/EUR.", _fxSpec("EUR"));
        assertEq(catalog.getIntentSpec("FX_NOW_EUR").toleranceBps, 50);
    }

    /// A removed intent loses its own kind: added back, it takes its prefix's.
    function test_RemoveIntent_ClearsItsOwnKind() public {
        _setKind("CHAT_COMPLETION", DET);
        facet.removeIntent("CHAT_COMPLETION");
        catalog.addIntent("CHAT_COMPLETION", "Chat completion.", _none());
        assertEq(facet.intentKind("CHAT_COMPLETION"), JUD);
    }

    function test_RemovePrefix_RevertsWhileIntentsExtendIt() public {
        vm.expectRevert("IntentCatalog: prefix has intents");
        facet.removePrefix("CHAT");
    }

    function test_RemovePrefix_RemovesAndReindexes() public {
        facet.removePrefix("FX_NOW");
        assertEq(facet.prefixKind("FX_NOW"), 0);
        (string[] memory prefixes,) = facet.getPrefixes();
        assertEq(prefixes.length, 4);
        assertEq(prefixes[3], "EMAIL_SECURITY", "the last one swaps into the gap");
        // The swapped one was reindexed: removing it works.
        facet.removePrefix("EMAIL_SECURITY");
        (prefixes,) = facet.getPrefixes();
        assertEq(prefixes.length, 3);
    }

    // ── canonical intents ───────────────────────────────────────────────

    function test_GetCanonicalIntents_MatchesFixture() public view {
        string[] memory intents = facet.getCanonicalIntents();
        assertEq(intents.length, 3);
        assertEq(intents[1], "CHAT_COMPLETION");
        assertTrue(facet.isCanonicalIntent("TEXT_GENERATION"));
        assertFalse(facet.isCanonicalIntent("CHAT"), "a prefix is not canonical");
    }

    function test_AddIntent_AddsAndReflects() public {
        catalog.addIntent("CHAT_SUMMARY", "Summarise a chat.", _none());

        assertEq(facet.canonicalIntentCount(), 4);
        assertTrue(facet.isCanonicalIntent("CHAT_SUMMARY"));
        string[] memory intents = facet.getCanonicalIntents();
        assertEq(intents[3], "CHAT_SUMMARY");
        assertEq(facet.intentKind("CHAT_SUMMARY"), JUD);
    }

    function test_AddIntent_EmitsIntentAdded() public {
        // IntentAdded carries the description it was called with, not "".
        vm.expectEmit(false, true, false, true);
        emit MinerRegistryFacet.IntentAdded("CHAT_SUMMARY", "Summarise a chat.", address(this));
        catalog.addIntent("CHAT_SUMMARY", "Summarise a chat.", _none());
    }

    function test_AddIntent_Idempotent() public {
        catalog.addIntent("CHAT_SUMMARY", "Summarise a chat.", _none());
        catalog.addIntent("CHAT_SUMMARY", "Summarise a chat.", _none());
        assertEq(facet.canonicalIntentCount(), 4);
    }

    function test_AddIntent_RevertsEmptyString() public {
        vm.expectRevert("MinerRegistryFacet: empty intent");
        catalog.addIntent("", "a description", _none());
    }

    function test_AddIntent_RevertsEmptyDescription() public {
        vm.expectRevert("MinerRegistryFacet: empty description");
        catalog.addIntent("CHAT_SUMMARY", "", _none());
    }

    function test_AddIntent_RevertsNonOwner() public {
        vm.prank(miner1);
        vm.expectRevert("not the owner");
        catalog.addIntent("CHAT_SUMMARY", "Summarise a chat.", _none());
    }

    function test_AddIntents_RevertsNonOwner() public {
        string[] memory batch = new string[](1);
        batch[0] = "CHAT_SUMMARY";
        vm.prank(miner1);
        vm.expectRevert("not the owner");
        catalog.addIntents(batch, new string[](1), new LibIntentCatalog.Spec[](1));
    }

    function test_AddIntent_RevertsWithoutPrefix() public {
        vm.expectRevert("IntentCatalog: no registered prefix");
        catalog.addIntent("EMBEDDINGS", "Vector embeddings.", _none());
        vm.expectRevert("IntentCatalog: no registered prefix");
        catalog.addIntent("CHATX_THING", "Not under CHAT: the separator is part of the rule.", _none());
    }

    function test_AddIntent_RevertsWhenNameIsAPrefix() public {
        vm.expectRevert("IntentCatalog: name is a prefix");
        catalog.addIntent("FX_NOW", "The prefix itself.", _fxSpec("EUR"));
    }

    // ── specs: what an intent's kind requires ──────────────────────────

    function test_Spec_DeterministicStoredAndEmitted() public {
        vm.expectEmit(false, false, false, true);
        emit MinerRegistryFacet.IntentSpecSet("FX_NOW_EUR", _fxSpec("EUR"));
        catalog.addIntent("FX_NOW_EUR", "USD/EUR mid-market rate.", _fxSpec("EUR"));

        LibIntentCatalog.Spec memory s = catalog.getIntentSpec("FX_NOW_EUR");
        assertEq(s.comparatorCode, 2);
        assertEq(s.toleranceBps, 50);
        assertEq(s.scale, 10_000);
        assertEq(s.questionKeys.length, 1);
        assertEq(s.questionKeys[0], "EUR");
        assertEq(facet.intentKind("FX_NOW_EUR"), DET);
    }

    function test_Spec_DeterministicNeedsKeys() public {
        LibIntentCatalog.Spec memory s = _fxSpec("EUR");
        s.questionKeys = new string[](0);
        vm.expectRevert("IntentCatalog: no question keys");
        catalog.addIntent("FX_NOW_EUR", "USD/EUR.", s);
    }

    function test_Spec_DeterministicNeedsScaleAndTolerance() public {
        LibIntentCatalog.Spec memory s = _fxSpec("EUR");
        s.scale = 0;
        vm.expectRevert("IntentCatalog: zero scale");
        catalog.addIntent("FX_NOW_EUR", "USD/EUR.", s);
        s = _fxSpec("EUR");
        s.toleranceBps = 0;
        vm.expectRevert("IntentCatalog: zero tolerance");
        catalog.addIntent("FX_NOW_EUR", "USD/EUR.", s);
    }

    function test_Spec_DeterministicRefusesFusion() public {
        LibIntentCatalog.Spec memory s = _fxSpec("EUR");
        s.fusion = "{}";
        vm.expectRevert("IntentCatalog: fusion is for hybrid intents");
        catalog.addIntent("FX_NOW_EUR", "USD/EUR.", s);
    }

    function test_Spec_HybridNeedsFusion() public {
        LibIntentCatalog.Spec memory s = _hybridSpec();
        s.fusion = "";
        vm.expectRevert("IntentCatalog: a hybrid intent needs fusion");
        catalog.addIntent("EMAIL_SECURITY_SPF", "Does the domain publish SPF?", s);

        catalog.addIntent("EMAIL_SECURITY_SPF", "Does the domain publish SPF?", _hybridSpec());
        assertEq(facet.intentKind("EMAIL_SECURITY_SPF"), HYB);
        assertGt(bytes(catalog.getIntentSpec("EMAIL_SECURITY_SPF").fusion).length, 0);
    }

    function test_Spec_JudgmentRefusesSpec() public {
        vm.expectRevert("IntentCatalog: a judgment intent takes no spec");
        catalog.addIntent("CHAT_SUMMARY", "Summarise a chat.", _fxSpec("EUR"));
    }

    /// The longest registered prefix decides the kind.
    function test_Spec_LongestPrefixDecidesKind() public {
        facet.addPrefix("FX", JUD);
        assertEq(facet.intentKind("FX_NOW_EUR"), DET, "FX_NOW is longer than FX");
        assertEq(facet.intentKind("FX_SPOT"), JUD);
    }

    function test_AddIntent_EditReplacesSpecAndDescription() public {
        catalog.addIntent("FX_NOW_EUR", "First.", _fxSpec("EUR"));
        LibIntentCatalog.Spec memory s = _fxSpec("EUR");
        s.toleranceBps = 75;
        catalog.addIntent("FX_NOW_EUR", "Second.", s);

        assertEq(facet.canonicalIntentCount(), 4, "an edit is not a new entry");
        assertEq(facet.getIntentDescription("FX_NOW_EUR"), "Second.");
        assertEq(catalog.getIntentSpec("FX_NOW_EUR").toleranceBps, 75);
    }

    // ── removeIntent ────────────────────────────────────────────────────

    function test_RemoveIntent_RemovesAndReindexes() public {
        // Remove index 0; the last element swaps into its slot (swap-and-pop).
        facet.removeIntent("LANGUAGE_GENERATION");

        assertEq(facet.canonicalIntentCount(), 2);
        assertFalse(facet.isCanonicalIntent("LANGUAGE_GENERATION"));
        string[] memory intents = facet.getCanonicalIntents();
        assertEq(intents[0], "TEXT_GENERATION");

        // The swapped element must have been reindexed.
        facet.removeIntent("TEXT_GENERATION");
        assertEq(facet.canonicalIntentCount(), 1);
        intents = facet.getCanonicalIntents();
        assertEq(intents[0], "CHAT_COMPLETION");
    }

    function test_RemoveIntent_ClearsDescriptionAndSpec() public {
        catalog.addIntent("FX_NOW_EUR", "Will be removed.", _fxSpec("EUR"));
        facet.removeIntent("FX_NOW_EUR");

        assertEq(facet.getIntentDescription("FX_NOW_EUR"), "");
        assertEq(catalog.getIntentSpec("FX_NOW_EUR").questionKeys.length, 0);
        assertFalse(facet.isCanonicalIntent("FX_NOW_EUR"));
    }

    function test_RemoveIntent_EmitsIntentRemoved() public {
        vm.expectEmit(false, true, false, true);
        emit MinerRegistryFacet.IntentRemoved("CHAT_COMPLETION", address(this));
        facet.removeIntent("CHAT_COMPLETION");
    }

    function test_RemoveIntent_RevertsNotPresent() public {
        vm.expectRevert("MinerRegistryFacet: intent not present");
        facet.removeIntent("NOT_A_REAL_INTENT");
    }

    function test_RemoveIntent_RevertsNonOwner() public {
        vm.prank(miner1);
        vm.expectRevert("not the owner");
        facet.removeIntent("CHAT_COMPLETION");
    }

    // ── registerMiner/updateMiner — supportedIntents ⊆ canonical ───────

    function test_Register_RevertsUnsupportedIntent() public {
        string[] memory bad = new string[](1);
        bad[0] = "NOT_A_REAL_INTENT";
        vm.prank(miner1);
        vm.expectRevert("MinerRegistryFacet: unsupported intent");
        facet.registerMiner("ipfs://QmX", YAML_HASH_1, feeAddr1, 10_000, bad);
    }

    function test_Register_RevertsMixedWithUnsupported() public {
        string[] memory mixed = new string[](2);
        mixed[0] = "CHAT_COMPLETION";
        mixed[1] = "NOT_A_REAL_INTENT";
        vm.prank(miner1);
        vm.expectRevert("MinerRegistryFacet: unsupported intent");
        facet.registerMiner("ipfs://QmX", YAML_HASH_1, feeAddr1, 10_000, mixed);
    }

    function test_UpdateMiner_RevertsUnsupportedIntent() public {
        uint256 oldId = _register1();

        string[] memory bad = new string[](1);
        bad[0] = "NOT_A_REAL_INTENT";
        vm.prank(miner1);
        vm.expectRevert("MinerRegistryFacet: unsupported intent");
        facet.updateMiner(oldId, "ipfs://QmSomeHash2", YAML_HASH_2, feeAddr2, 50_000, bad);

        // Atomicity: the reverted update must not have deregistered the old record.
        (,,, bool active,,,,) = facet.getMiner(oldId);
        assertTrue(active);
    }

    function test_Register_AfterRemoveIntent_Reverts() public {
        facet.removeIntent("CHAT_COMPLETION");

        vm.prank(miner1);
        vm.expectRevert("MinerRegistryFacet: unsupported intent");
        facet.registerMiner("ipfs://QmX", YAML_HASH_1, feeAddr1, 10_000, intentsSingle);
    }

    function test_Register_AfterAddIntent_Succeeds() public {
        catalog.addIntent("FX_NOW_EUR", "USD/EUR.", _fxSpec("EUR"));

        string[] memory withNew = new string[](1);
        withNew[0] = "FX_NOW_EUR";
        vm.prank(miner1);
        uint256 id = facet.registerMiner("ipfs://QmX", YAML_HASH_1, feeAddr1, 10_000, withNew);
        assertEq(id, 1);
    }

    // ── intent descriptions ─────────────────────────────────────────────

    function test_AddIntents_SetsDescriptionsPairedByIndex() public {
        string[] memory intents = new string[](2);
        intents[0] = "CHAT_A";
        intents[1] = "CHAT_B";
        string[] memory descriptions = new string[](2);
        descriptions[0] = "Description A.";
        descriptions[1] = "Description B.";

        catalog.addIntents(intents, descriptions, new LibIntentCatalog.Spec[](2));

        assertEq(facet.getIntentDescription("CHAT_A"), "Description A.");
        assertEq(facet.getIntentDescription("CHAT_B"), "Description B.");
    }

    function test_AddIntents_RevertsOnLengthMismatch() public {
        string[] memory intents = new string[](2);
        intents[0] = "CHAT_A";
        intents[1] = "CHAT_B";
        string[] memory descriptions = new string[](1);
        descriptions[0] = "Only one description.";

        vm.expectRevert("IntentCatalog: length mismatch");
        catalog.addIntents(intents, descriptions, new LibIntentCatalog.Spec[](2));
    }

    function test_GetIntentDescription_EmptyForNonCanonical() public view {
        assertEq(facet.getIntentDescription("NOT_A_REAL_INTENT"), "");
    }

    function test_GetCanonicalIntentsWithDescriptions_MatchesGetCanonicalIntents() public {
        catalog.addIntent("CHAT_SUMMARY", "A fresh intent.", _none());

        (string[] memory intents, string[] memory descriptions) = facet.getCanonicalIntentsWithDescriptions();
        string[] memory plainIntents = facet.getCanonicalIntents();

        assertEq(intents.length, plainIntents.length);
        assertEq(descriptions.length, intents.length);
        for (uint256 i = 0; i < intents.length; i++) {
            assertEq(intents[i], plainIntents[i]);
        }
        assertEq(intents[intents.length - 1], "CHAT_SUMMARY");
        assertEq(descriptions[descriptions.length - 1], "A fresh intent.");
    }

    function test_Register_BeforeSeed_NotEnforced() public {
        // A fresh, unseeded diamond must not enforce the subset check, so deploy
        // scripts that register miners before seeding keep working.
        MinerRegistryFacet unseeded = MinerRegistryFacet(_deployDiamond());
        assertEq(unseeded.canonicalIntentCount(), 0);
        unseeded.closeMigration(); // registration waits for it (D-R01); seeds nothing

        string[] memory anything = new string[](1);
        anything[0] = "NOT_A_REAL_INTENT";
        vm.prank(miner1);
        uint256 id = unseeded.registerMiner("ipfs://QmX", YAML_HASH_1, feeAddr1, 10_000, anything);
        assertEq(id, 1);
    }

    // ── proposals (no bond here: proposalUsd 0; see MinerBond.t.sol) ────

    function test_Propose_PendsWithoutBecomingCanonical() public {
        vm.prank(miner1);
        vm.expectEmit(false, true, false, true);
        emit MinerRegistryFacet.IntentProposed("FX_NOW_JPY", miner1, "USD/JPY.", _fxSpec("JPY"), 0);
        catalog.proposeIntent("FX_NOW_JPY", "USD/JPY.", _fxSpec("JPY"));

        assertFalse(facet.isCanonicalIntent("FX_NOW_JPY"), "pending is not canonical");
        LibIntentCatalog.Proposal memory p = catalog.getIntentProposal("FX_NOW_JPY");
        assertEq(p.proposer, miner1);
        assertEq(p.spec.questionKeys[0], "JPY");
    }

    function test_Propose_ChecksLikeAdd() public {
        vm.prank(miner1);
        vm.expectRevert("IntentCatalog: no registered prefix");
        catalog.proposeIntent("EMBEDDINGS", "Vector embeddings.", _none());

        vm.prank(miner1);
        vm.expectRevert("IntentCatalog: a judgment intent takes no spec");
        catalog.proposeIntent("CHAT_SUMMARY", "Summarise.", _fxSpec("EUR"));

        vm.prank(miner1);
        vm.expectRevert("IntentCatalog: intent exists");
        catalog.proposeIntent("CHAT_COMPLETION", "Already canonical.", _none());
    }

    function test_Propose_AgainEditsOnlyForTheProposer() public {
        vm.prank(miner1);
        catalog.proposeIntent("FX_NOW_JPY", "First.", _fxSpec("JPY"));
        vm.prank(miner1);
        catalog.proposeIntent("FX_NOW_JPY", "Second.", _fxSpec("JPY"));
        assertEq(catalog.getIntentProposal("FX_NOW_JPY").description, "Second.");

        vm.prank(miner2);
        vm.expectRevert("IntentCatalog: proposed by someone else");
        catalog.proposeIntent("FX_NOW_JPY", "Hijack.", _fxSpec("JPY"));
    }

    function test_Approve_AddsWithTheAdminsEdit() public {
        vm.prank(miner1);
        catalog.proposeIntent("FX_NOW_JPY", "Proposed.", _fxSpec("JPY"));

        LibIntentCatalog.Spec memory edited = _fxSpec("JPY");
        edited.toleranceBps = 80;
        vm.expectEmit(false, true, false, true);
        emit MinerRegistryFacet.IntentProposalResolved("FX_NOW_JPY", miner1, 1, 0);
        catalog.approveIntent("FX_NOW_JPY", "Approved.", edited);

        assertTrue(facet.isCanonicalIntent("FX_NOW_JPY"));
        assertEq(facet.getIntentDescription("FX_NOW_JPY"), "Approved.");
        assertEq(catalog.getIntentSpec("FX_NOW_JPY").toleranceBps, 80);
        assertEq(catalog.getIntentProposal("FX_NOW_JPY").proposer, address(0), "the proposal is gone");
    }

    function test_Approve_RevertsNonOwnerAndWithoutProposal() public {
        vm.prank(miner1);
        catalog.proposeIntent("FX_NOW_JPY", "Proposed.", _fxSpec("JPY"));

        vm.prank(miner1);
        vm.expectRevert("not the owner");
        catalog.approveIntent("FX_NOW_JPY", "Proposed.", _fxSpec("JPY"));

        vm.expectRevert("IntentCatalog: no pending proposal");
        catalog.approveIntent("FX_NOW_CHF", "Never proposed.", _fxSpec("CHF"));
    }

    function test_Reject_NeverBecomesCanonical() public {
        vm.prank(miner1);
        catalog.proposeIntent("FX_NOW_JPY", "Proposed.", _fxSpec("JPY"));

        vm.expectEmit(false, true, false, true);
        emit MinerRegistryFacet.IntentProposalResolved("FX_NOW_JPY", miner1, 2, 0);
        catalog.rejectIntent("FX_NOW_JPY");

        assertFalse(facet.isCanonicalIntent("FX_NOW_JPY"));
        assertEq(catalog.getIntentProposal("FX_NOW_JPY").proposer, address(0));
    }

    function test_Withdraw_OnlyByTheProposer() public {
        vm.prank(miner1);
        catalog.proposeIntent("FX_NOW_JPY", "Proposed.", _fxSpec("JPY"));

        vm.prank(miner2);
        vm.expectRevert("IntentCatalog: not your proposal");
        catalog.withdrawProposal("FX_NOW_JPY");

        vm.prank(miner1);
        catalog.withdrawProposal("FX_NOW_JPY");
        assertEq(catalog.getIntentProposal("FX_NOW_JPY").proposer, address(0));
    }

    function test_ProposalParams_AdminOnly() public {
        catalog.setIntentProposalParams(1_000_000, true);
        (uint64 usd, bool keep) = catalog.intentProposalParams();
        assertEq(usd, 1_000_000);
        assertTrue(keep);

        vm.prank(miner1);
        vm.expectRevert("not the owner");
        catalog.setIntentProposalParams(0, false);
    }

    // ── intent catalog files (script/intents/, RegisterIntentCatalog) ───

    /// A checked-in catalog file is what RegisterIntentCatalog sends on chain;
    /// checked here against the contract's own rules, so a file that would
    /// revert on chain fails in CI instead. FX_NOW is a prefix; its three
    /// currencies are intents, one question each, with FX_NOW's settings and
    /// response format.
    function test_CatalogFile_FxNowChildren() public {
        RegisterIntentCatalog script = new RegisterIntentCatalog();
        (string[] memory intents, string[] memory descriptions, LibIntentCatalog.Spec[] memory specs) =
            script.parseIntents(vm.readFile(string.concat(vm.projectRoot(), "/script/intents/fx_now.json")));
        assertEq(intents.length, 3);
        catalog.addIntents(intents, descriptions, specs); // setUp made FX_NOW a deterministic prefix

        string[3] memory want = ["EUR", "CAD", "SEK"];
        for (uint256 i = 0; i < 3; i++) {
            string memory name = string.concat("FX_NOW_", want[i]);
            assertEq(intents[i], name);
            assertTrue(facet.isCanonicalIntent(name));
            assertEq(facet.intentKind(name), DET, "takes FX_NOW's kind");
            LibIntentCatalog.Spec memory s = catalog.getIntentSpec(name);
            assertEq(s.questionKeys.length, 1, "one question per child");
            assertEq(s.questionKeys[0], want[i]);
            assertEq(s.comparatorCode, 2);
            assertEq(s.toleranceBps, 50);
            assertEq(s.scale, 10_000);
            assertGt(bytes(s.responseFormat).length, 0, "carries its response format");
        }

        // A miner registers for the currencies it can quote, not the prefix.
        string[] memory cadOnly = new string[](1);
        cadOnly[0] = "FX_NOW_CAD";
        vm.prank(miner1);
        facet.registerMiner("ipfs://boc", YAML_HASH_1, feeAddr1, 10_000, cadOnly);
    }
}
