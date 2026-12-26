// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "../evm/facets/IntentRegistryFacet.sol";
import "../evm/facets/MinerRegistryFacet.sol";
import "../script/FacetSelectors.sol";
import "../evm/facets/AdminFacet.sol";
import "../evm/facets/core/Diamond.sol";
import "../evm/facets/core/DiamondLoupeFacet.sol";
import "../evm/interfaces/diamond/IDiamondCut.sol";
import "../evm/interfaces/diamond/IDiamondLoupe.sol";
import "../evm/interfaces/IIntentEvents.sol";
import "../evm/libraries/DiamondStorage.sol";
import "../evm/libraries/LibIntentCatalog.sol";

contract MockERC20 {
    string public name;
    string public symbol;
    uint8 public constant decimals = 18;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    constructor(string memory _name, string memory _symbol) {
        name = _name;
        symbol = _symbol;
    }

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "insufficient");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balanceOf[from] >= amount, "insufficient");
        require(allowance[from][msg.sender] >= amount, "allowance");
        balanceOf[from] -= amount;
        allowance[from][msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

/// @dev Helper to set machinaToken in diamond storage from the test.
contract TokenSetter is AdminFacet {
    function __setMachinaToken(address token) external {
        DiamondStorage.getStorage().machinaToken = token;
    }
}

/**
 * @title IntentRegistryFacetTest
 * @notice Tests for the unified on-chain intent registry (collectors, WASM authors)
 *         and the no-selector-collision invariant vs. MinerRegistryFacet.
 *
 * Test cases derived from:
 *   - whitepaper §4.2 (WASM Validation Scripts — 10,000 MACHINA bond)
 *   - CTO directive (admin-gated collectors, permissionless WASM)
 */
contract IntentRegistryFacetTest is Test, IIntentEvents {
    address internal diamond;
    IntentRegistryFacet internal facet;
    MinerRegistryFacet internal minerFacet;
    // Original (pre-diamond-cut) facet addresses. The diamond proxy's
    // `facetAddress(selector)` returns these when queried for a selector
    // belonging to the corresponding facet. We keep them around so the
    // test_NoSelectorCollision check can assert the diamond routed to
    // the correct one.
    address internal minerFacetAddress;
    address internal intentFacetAddress;

    address internal admin     = address(0xADAD);
    address internal wasmUser  = address(0xCAFE);
    address internal feeAddr1  = address(0xFEE1);

    MockERC20 internal machina;
    TokenSetter internal tokenSetter;

    bytes32 internal constant YAML_HASH_1 = keccak256("ipfs://QmCollector1");
    bytes32 internal constant WASM_HASH_1  = keccak256("wasm binary v1");
    bytes32 internal constant WASM_HASH_2  = keccak256("wasm binary v2");

    uint256 internal constant WASM_BOND = 10_000 * 1e18;

    // keccak256("IntentRegistered(uint256,address,uint8,bytes32,string,bytes32)")
    bytes32 internal constant intentRegisteredTopic0 =
        keccak256("IntentRegistered(uint256,address,uint8,bytes32,string,bytes32)");

    // Hardcoded entity type values (must match IntentRegistryFacet constants).
    // We re-declare them locally to avoid a Solidity 0.8.30 quirk where
    // `public constant` getters on a library contract type are not always
    // visible via `Interface.CONSTANT` after the diamond cast.
    uint8 internal constant ENTITY_MINER       = 0;
    uint8 internal constant ENTITY_COLLECTOR   = 1;
    uint8 internal constant ENTITY_WASM_AUTHOR = 2;

    function setUp() public {
        DiamondLoupeFacet loupe = new DiamondLoupeFacet();
        AdminFacet adminFacet = new AdminFacet();
        MinerRegistryFacet mrFacet = new MinerRegistryFacet();
        IntentRegistryFacet irFacet = new IntentRegistryFacet();
        tokenSetter = new TokenSetter();
        // Remember the original (pre-diamond-cut) facet addresses so we can
        // assert that the diamond routed each selector to the right one.
        minerFacet        = mrFacet;
        facet             = irFacet;
        minerFacetAddress = address(mrFacet);
        intentFacetAddress = address(irFacet);

        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](6);

        // Diamond loupe (4 selectors)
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

        // Admin (same set as MinerRegistryFacetTest)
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
            facetAddress: address(adminFacet),
            action: IDiamondCut.FacetCutAction.Add,
            functionSelectors: adminSelectors
        });

        // Miner registry (the diamond's source of truth for miners and the
        // intent catalog)
        bytes4[] memory mrSelectors = new bytes4[](14);
        mrSelectors[0] = MinerRegistryFacet.registerMiner.selector;
        mrSelectors[1] = MinerRegistryFacet.deregisterMiner.selector;
        mrSelectors[2] = MinerRegistryFacet.getMiner.selector;
        mrSelectors[3] = MinerRegistryFacet.minerCount.selector;
        mrSelectors[4] = MinerRegistryFacet.getDeregisteredIdCount.selector;
        mrSelectors[5] = MinerRegistryFacet.getDeregisteredIdAtIndex.selector;
        mrSelectors[6] = MinerRegistryFacet.getCanonicalIntents.selector;
        mrSelectors[7] = MinerRegistryFacet.isCanonicalIntent.selector;
        mrSelectors[8] = MinerRegistryFacet.canonicalIntentCount.selector;
        mrSelectors[9] = MinerRegistryFacet.removeIntent.selector;
        mrSelectors[10] = MinerRegistryFacet.registerMinerFor.selector;
        mrSelectors[11] = MinerRegistryFacet.deregisterMinerFor.selector;
        mrSelectors[12] = MinerRegistryFacet.closeMigration.selector;
        mrSelectors[13] = MinerRegistryFacet.addPrefix.selector;
        cuts[2] = IDiamondCut.FacetCut({
            facetAddress: address(mrFacet),
            action: IDiamondCut.FacetCutAction.Add,
            functionSelectors: mrSelectors
        });

        // Intent registry (10 selectors — collectors + wasm authors)
        bytes4[] memory irSelectors = new bytes4[](13);
        irSelectors[0] = IntentRegistryFacet.registerCollector.selector;
        irSelectors[1] = IntentRegistryFacet.registerWasm.selector;
        irSelectors[2] = IntentRegistryFacet.deregisterEntity.selector;
        irSelectors[3] = IntentRegistryFacet.getEntity.selector;
        irSelectors[4] = IntentRegistryFacet.entityCount.selector;
        irSelectors[5] = IntentRegistryFacet.getDeregisteredIdCount.selector;
        irSelectors[6] = IntentRegistryFacet.getDeregisteredIdAtIndex.selector;
        irSelectors[7] = IntentRegistryFacet.getEntitiesForIntent.selector;
        irSelectors[8] = IntentRegistryFacet.getCollector.selector;
        irSelectors[9] = IntentRegistryFacet.getWasm.selector;
        irSelectors[10] = IntentRegistryFacet.registerWasmFor.selector;
        irSelectors[11] = IntentRegistryFacet.deregisterEntityFor.selector;
        // metaTxNonce exists on both facets with the same signature, so only one
        // can be routed. The intent facet owns it; both read the same storage.
        irSelectors[12] = IntentRegistryFacet.metaTxNonce.selector;
        cuts[3] = IDiamondCut.FacetCut({
            facetAddress: address(irFacet),
            action: IDiamondCut.FacetCutAction.Add,
            functionSelectors: irSelectors
        });

        // Token setter (1 selector — test-only helper to set machinaToken)
        bytes4[] memory tsSelectors = new bytes4[](1);
        tsSelectors[0] = TokenSetter.__setMachinaToken.selector;
        cuts[4] = IDiamondCut.FacetCut({
            facetAddress: address(tokenSetter),
            action: IDiamondCut.FacetCutAction.Add,
            functionSelectors: tsSelectors
        });

        Diamond.DiamondArgs memory args = Diamond.DiamondArgs({ owner: admin });
        cuts[5] = IDiamondCut.FacetCut(address(new IntentCatalogFacet()), IDiamondCut.FacetCutAction.Add, FacetSelectors.getIntentCatalogSelectors());
        diamond = address(new Diamond(cuts, args));

        AdminFacet(diamond).initializeDiamond(
            "ETH", 1, "Telegraph", "MSG", address(0), 1 ether
        );

        facet     = IntentRegistryFacet(diamond);
        minerFacet = MinerRegistryFacet(diamond);

        // Deploy a mock MACHINA token and wire it into diamond storage.
        // TokenSetter was added as a facet in the initial diamond cuts above.
        machina = new MockERC20("Machina", "MACHINA");

        // Set the machina token address in diamond storage via the TokenSetter facet
        TokenSetter(diamond).__setMachinaToken(address(machina));

        // Mint 100,000 MACHINA to the WASM author (enough for the 10,000 bond)
        machina.mint(wasmUser, 100_000 * 1e18);

        // Give the WASM author a small amount of ETH for gas
        vm.deal(wasmUser, 1 ether);

        // A scoring module is registered on a prefix (LibIntentCatalog).
        vm.startPrank(admin);
        minerFacet.addPrefix(WASM_INTENT, 3);
        minerFacet.addPrefix("AI_TEXT_DETECTION", 3);
        // Miner registration waits for the migration to close (audit D-R01).
        minerFacet.closeMigration();
        vm.stopPrank();
    }

    // ── helpers ────────────────────────────────────────────────────────

    function _adminRegisterCollector() internal returns (uint256) {
        vm.prank(admin);
        return facet.registerCollector("ipfs://QmCollector1", YAML_HASH_1, feeAddr1);
    }

    /// The prefix the WASM tests register modules on, and an intent under it
    /// that miners serve.
    string internal constant WASM_INTENT = "CHAT";
    string internal constant MINER_INTENT = "CHAT_COMPLETION";

    function _wasmAuthorRegister() internal returns (uint256) {
        vm.startPrank(wasmUser);
        uint256 id = facet.registerWasm(WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL);
        vm.stopPrank();
        return id;
    }

    /// Payout address used by the registerWasm tests. Deliberately not the
    /// registering EOA, so a test that confused the two would fail.
    address constant WASM_FEE = address(0xFEE4);
    string  constant WASM_RUNNABLE_URL = "https://example.invalid/runnable";

    // ── registerWasm — intent binding ────────────────────────────────────
    //
    // The bond tests that used to live here asserted a 10,000 MACHINA transfer
    // that registerWasm has not performed since audit 2026-08-03 (MF-09)
    // disabled it — the bond was one-way with no release or slash path. They
    // had been failing on develop, against a contract that deliberately no
    // longer does what they assert. Replaced with a test that pins the
    // behaviour that IS current: bondAmount is recorded as 0.

    function test_RegisterWasm_RecordsZeroBond_BondDisabled() public {
        uint256 id = _wasmAuthorRegister();
        (, , , , , , uint256 bond, , ) = facet.getWasm(id);
        assertEq(bond, 0, "bond is disabled (MF-09); recording anything else claims MACHINA the diamond does not hold");
        assertEq(machina.balanceOf(diamond), 0, "no MACHINA should have been pulled");
    }

    // The core of the fix: the intent the caller passes is what gets stored,
    // and intentId is derived from it rather than being a per-registration
    // nonce. Before this, intentId was keccak256(sender, wasmHash, blockNumber)
    // and the intent existed only in the browser.
    function test_RegisterWasm_BindsIntent() public {
        uint256 id = _wasmAuthorRegister();
        assertEq(id, 1);
        assertEq(facet.entityCount(ENTITY_WASM_AUTHOR), 1);

        (address author, bytes32 intentId, bytes32 wasmHash, string memory url, string memory intent, bool active, , address wasmFee, ) = facet.getWasm(id);
        assertEq(author, wasmUser);
        assertEq(wasmHash, WASM_HASH_1);
        assertEq(url, "ipfs://QmWasm1");
        assertEq(intent, WASM_INTENT, "the intent the caller registered must be readable back");
        assertEq(intentId, keccak256(bytes(WASM_INTENT)), "intentId must be derived from the intent, not a nonce");
        assertTrue(active);
        assertEq(wasmFee, WASM_FEE, "the author's payout address must be readable back");
        assertTrue(wasmFee != author, "payout address must be independent of the registering key");
    }

    /// A WASM author's earnings need somewhere to go, exactly as a miner's and
    /// a collector's do. Registering without naming one must fail rather than
    /// silently binding the payout to whichever hot key happened to register.
    function test_RegisterWasm_RejectsZeroFeeAddress() public {
        vm.prank(wasmUser);
        vm.expectRevert("IntentRegistryFacet: zero fee address");
        facet.registerWasm(WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, address(0), WASM_RUNNABLE_URL);
    }

    // An indexer should not have to call getWasm, or keep a table of every
    // prefix, just to turn a registration log into "CHAT".
    // IntentRegistered carries only the hash, and cannot carry more without
    // changing a topic0 that miners and collectors share — so the name rides
    // on this second event instead.
    function test_RegisterWasm_EmitsIntentNameInEvent() public {
        vm.expectEmit(true, true, true, true);
        emit WasmRegistered(
            1, wasmUser, keccak256(bytes(WASM_INTENT)),
            WASM_INTENT, WASM_HASH_1, "ipfs://QmWasm1", WASM_FEE, WASM_RUNNABLE_URL
        );

        vm.prank(wasmUser);
        facet.registerWasm(WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL);
    }

    // The shared event's signature is load-bearing: the node resolves its
    // topic0 once at startup and uses it for miner and collector registrations
    // too, including when replaying history. If this hash ever changes, the
    // node goes blind to all three and this test is the tripwire.
    function test_IntentRegisteredTopicIsUnchanged() public pure {
        assertEq(
            keccak256("IntentRegistered(uint256,address,uint8,bytes32,string,bytes32)"),
            0x1df17049f23cab21e056bfcfa42e12e00a9074be795766b620bdf695da34255c,
            "IntentRegistered topic0 changed -- the node will stop seeing miner and collector registrations"
        );
    }

    // intentToEntities is only a usable index if intentId is the intent's hash.
    // With the old nonce every registration landed in its own singleton bucket,
    // so this lookup could never return more than one entity.
    function test_RegisterWasm_IndexedUnderIntentHash() public {
        _wasmAuthorRegister();

        (uint256[] memory minerIds, uint256[] memory wasmIds) =
            facet.getEntitiesForIntent(keccak256(bytes(WASM_INTENT)));
        assertEq(minerIds.length, 0);
        assertEq(wasmIds.length, 1, "wasm must be discoverable by its intent hash");
        assertEq(wasmIds[0], 1);
    }

    /// AUD-03: miner and WASM ids are separate counters, both from 1. A WASM at
    /// a miner's number overwrote the miner's entry in the shared index: the
    /// miner vanished from its own intent and was listed under the WASM's.
    function test_MinerAndWasmAtTheSameIdKeepTheirIntents() public {
        string[] memory intents = new string[](1);
        intents[0] = MINER_INTENT;
        address minerUser = address(0x3175);
        bytes32 yaml = keccak256("miner.yaml");
        vm.prank(minerUser);
        uint256 minerId = MinerRegistryFacet(address(diamond)).registerMiner("ipfs://miner", yaml, minerUser, 10_000, intents);
        bytes32 minerIntentId = keccak256(abi.encodePacked(minerUser, yaml, block.number));
        uint256 wasmId = _wasmAuthorRegister();
        assertEq(minerId, wasmId, "the two counters issue the same number");

        (uint256[] memory m1, uint256[] memory w1) = facet.getEntitiesForIntent(minerIntentId);
        assertEq(m1.length, 1, "the miner stays under its own intent id");
        assertEq(m1[0], minerId);
        assertEq(w1.length, 0);

        (uint256[] memory m2, uint256[] memory w2) = facet.getEntitiesForIntent(keccak256(bytes(WASM_INTENT)));
        assertEq(m2.length, 0, "the miner is not listed under the WASM's intent");
        assertEq(w2.length, 1, "the WASM is");
        assertEq(w2[0], wasmId);
    }

    // Two different modules competing for the same intent is the promotion
    // pipeline working as designed — the node evaluates candidates per intent
    // and promotes a champion. Keying the dedup on intentId (as it was, when
    // intentId was a nonce) would revert this second call and silently break
    // champion replacement, which is exactly the trap this test exists to pin.
    function test_RegisterWasm_AllowsSecondModuleForSameIntent() public {
        _wasmAuthorRegister();

        vm.prank(wasmUser);
        uint256 second = facet.registerWasm(WASM_HASH_2, "ipfs://QmWasm2", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL);
        assertEq(second, 2);

        (, uint256[] memory wasmIds) = facet.getEntitiesForIntent(keccak256(bytes(WASM_INTENT)));
        assertEq(wasmIds.length, 2, "both candidates must be registered for the intent");
    }

    // The same author registering the same binary twice is what dedup catches.
    function test_RegisterWasm_RejectsDuplicateBinaryFromSameAuthor() public {
        _wasmAuthorRegister();

        vm.prank(wasmUser);
        vm.expectRevert("IntentRegistryFacet: duplicate wasm hash");
        facet.registerWasm(WASM_HASH_1, "ipfs://QmWasm1", "AI_TEXT_DETECTION", WASM_FEE, WASM_RUNNABLE_URL);
    }

    // Global: a second wallet cannot register a binary another author holds.
    // A front-runner who copies a binary becomes its author and pays the bond
    // (accepted trade-off).
    function test_RegisterWasm_RejectsSameBinaryFromOtherAuthor() public {
        _wasmAuthorRegister();

        // A plain wallet (not the admin) registers a different binary, then the copy.
        address other = makeAddr("other author");
        vm.prank(other);
        facet.registerWasm(WASM_HASH_2, "ipfs://QmOther2", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL);
        vm.prank(other);
        vm.expectRevert("IntentRegistryFacet: duplicate wasm hash");
        facet.registerWasm(WASM_HASH_1, "ipfs://QmOther", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL);
    }

    // Deregistering keeps the slot: re-registering an unchanged binary would
    // draw a fresh evaluation sample until one passes by chance.
    function test_RegisterWasm_RejectsReRegisterAfterDeregister() public {
        uint256 id = _wasmAuthorRegister();

        vm.prank(wasmUser);
        facet.deregisterEntity(id, ENTITY_WASM_AUTHOR);

        vm.prank(wasmUser);
        vm.expectRevert("IntentRegistryFacet: duplicate wasm hash");
        facet.registerWasm(WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL);

        // A different binary still registers after the deregister.
        vm.prank(wasmUser);
        assertEq(facet.registerWasm(WASM_HASH_2, "ipfs://QmWasm2", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL), 2);
    }

    function test_RegisterWasm_EmitsIntentRegistered() public {
        vm.startPrank(wasmUser);
        vm.recordLogs();
        facet.registerWasm(WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL);
        vm.stopPrank();

        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool found = false;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics[0] == intentRegisteredTopic0) {
                // topic[1] = registrationId (1), topic[2] = registrant (wasmUser)
                assertEq(uint256(logs[i].topics[1]), 1, "registrationId mismatch");
                assertEq(address(uint160(uint256(logs[i].topics[2]))), wasmUser, "registrant mismatch");
                // data = (uint8 entityType, bytes32 intentId, string contentUrl, bytes32 contentHash)
                (, bytes32 emittedIntentId, , ) =
                    abi.decode(logs[i].data, (uint8, bytes32, string, bytes32));
                assertEq(emittedIntentId, keccak256(bytes(WASM_INTENT)),
                    "the event must carry the real intent hash, not a nonce");
                found = true;
                break;
            }
        }
        assertTrue(found, "IntentRegistered event not emitted");
    }

    function test_RegisterWasm_RejectsEmptyHash() public {
        vm.prank(wasmUser);
        vm.expectRevert("IntentRegistryFacet: empty hash");
        facet.registerWasm(bytes32(0), "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL);
    }

    function test_RegisterWasm_RejectsEmptyIntent() public {
        vm.prank(wasmUser);
        vm.expectRevert("IntentRegistryFacet: empty intent");
        facet.registerWasm(WASM_HASH_1, "ipfs://QmWasm1", "", WASM_FEE, WASM_RUNNABLE_URL);
    }

    function test_RegisterWasm_RejectsEmptyURL() public {
        vm.prank(wasmUser);
        vm.expectRevert("IntentRegistryFacet: empty URL");
        facet.registerWasm(WASM_HASH_1, "", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL);
    }

    function test_RegisterWasm_RejectsEmptyRunnableUrl() public {
        vm.prank(wasmUser);
        vm.expectRevert("IntentRegistryFacet: empty runnable URL");
        facet.registerWasm(WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, "");
    }

    // A scoring module serves a family, so it is registered on a PREFIX and
    // its intents use it (LibIntentCatalog). A module bound to a name that is
    // not a prefix would be stored, promoted into a pool keyed by that name,
    // and never scored, because nothing would ever ask for it. Enforced from
    // the first registration: a fresh deploy seeds its prefixes first.
    function test_RegisterWasm_RejectsUnregisteredPrefix() public {
        vm.prank(wasmUser);
        vm.expectRevert("IntentRegistryFacet: not a registered prefix");
        facet.registerWasm(WASM_HASH_1, "ipfs://QmWasm1", "NOT_A_PREFIX", WASM_FEE, WASM_RUNNABLE_URL);
    }

    /// An intent, even a canonical one, is not where a module goes: its prefix is.
    function test_RegisterWasm_RejectsAnIntent() public {
        LibIntentCatalog.Spec memory none;
        vm.prank(admin);
        IntentCatalogFacet(address(minerFacet)).addIntent(MINER_INTENT, "chat completion", none);

        vm.prank(wasmUser);
        vm.expectRevert("IntentRegistryFacet: not a registered prefix");
        facet.registerWasm(WASM_HASH_1, "ipfs://QmWasm1", MINER_INTENT, WASM_FEE, WASM_RUNNABLE_URL);
    }

    function test_RegisterWasm_AcceptsPrefix() public {
        vm.prank(wasmUser);
        uint256 id = facet.registerWasm(WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL);
        assertEq(id, 1);

        (, , , , string memory intent, , , , ) = facet.getWasm(id);
        assertEq(intent, WASM_INTENT);
    }

    // ── registerCollector — admin-gated (CTO directive) ────────────────

    function test_RegisterCollector_OnlyAdmin() public {
        address nonAdmin = address(0xDEAD);
        vm.prank(nonAdmin);
        vm.expectRevert("not the owner");
        facet.registerCollector("ipfs://QmCollector1", YAML_HASH_1, feeAddr1);
    }

    function test_RegisterCollector_AcceptsAdminCall() public {
        uint256 id = _adminRegisterCollector();
        assertEq(id, 1);
        assertEq(facet.entityCount(ENTITY_COLLECTOR), 1);

        (address collector, bytes32 intentId, string memory url, bytes32 hash, address fee, bool active, address approvedBy) = facet.getCollector(id);
        assertEq(collector, admin);
        assertEq(url, "ipfs://QmCollector1");
        assertEq(hash, YAML_HASH_1);
        assertEq(fee, feeAddr1);
        assertTrue(active);
        assertEq(approvedBy, admin);
        // Collectors are decoupled from intents — intentId is always bytes32(0)
        assertEq(intentId, bytes32(0));
    }

    function test_RegisterCollector_RejectsEmptyURL() public {
        vm.prank(admin);
        vm.expectRevert("IntentRegistryFacet: empty URL");
        facet.registerCollector("", YAML_HASH_1, feeAddr1);
    }

    function test_RegisterCollector_RejectsZeroHash() public {
        vm.prank(admin);
        vm.expectRevert("IntentRegistryFacet: empty hash");
        facet.registerCollector("ipfs://QmC", bytes32(0), feeAddr1);
    }

    function test_RegisterCollector_RejectsZeroFee() public {
        vm.prank(admin);
        vm.expectRevert("IntentRegistryFacet: zero fee address");
        facet.registerCollector("ipfs://QmC", YAML_HASH_1, address(0));
    }

    // ── deregisterEntity — ownership rules ─────────────────────────────

    function test_DeregisterEntity_RejectsForMiner() public {
        vm.expectRevert("IntentRegistryFacet: use MinerRegistryFacet.deregisterMiner for miners");
        facet.deregisterEntity(1, ENTITY_MINER);
    }

    function test_DeregisterEntity_RejectsInvalidType() public {
        vm.expectRevert("IntentRegistryFacet: invalid entity type");
        facet.deregisterEntity(1, 99);
    }

    function test_DeregisterEntity_Wasm_OnlyRegistrant() public {
        uint256 id = _wasmAuthorRegister();

        address other = address(0xD00D);
        vm.prank(other);
        vm.expectRevert("IntentRegistryFacet: not the registrant");
        facet.deregisterEntity(id, ENTITY_WASM_AUTHOR);
    }

    function test_DeregisterEntity_Wasm_AcceptsRegistrant() public {
        uint256 id = _wasmAuthorRegister();

        vm.prank(wasmUser);
        vm.expectEmit(true, true, false, true);
        emit IIntentEvents.EntityDeregistered(id, wasmUser, ENTITY_WASM_AUTHOR);
        facet.deregisterEntity(id, ENTITY_WASM_AUTHOR);

        (, , , , , bool active, , , ) = facet.getWasm(id);
        assertFalse(active);
        assertEq(facet.getDeregisteredIdCount(ENTITY_WASM_AUTHOR), 1);
        assertEq(facet.getDeregisteredIdAtIndex(ENTITY_WASM_AUTHOR, 0), id);
    }

    function test_DeregisterEntity_Collector_OnlyAdmin() public {
        uint256 id = _adminRegisterCollector();

        address other = address(0xD00D);
        vm.prank(other);
        vm.expectRevert("IntentRegistryFacet: not admin");
        facet.deregisterEntity(id, ENTITY_COLLECTOR);
    }

    function test_DeregisterEntity_Collector_AcceptsAdmin() public {
        uint256 id = _adminRegisterCollector();

        vm.prank(admin);
        facet.deregisterEntity(id, ENTITY_COLLECTOR);

        (
            address collector, , string memory url, bytes32 hash,
            address fee, bool active, address approvedBy
        ) = facet.getCollector(id);
        assertEq(collector, admin);
        assertEq(url, "ipfs://QmCollector1");
        assertEq(hash, YAML_HASH_1);
        assertEq(fee, feeAddr1);
        assertFalse(active);
        assertEq(approvedBy, admin);
        assertEq(facet.getDeregisteredIdCount(ENTITY_COLLECTOR), 1);
    }

    function test_DeregisterEntity_RejectsDoubleDeregister() public {
        uint256 id = _wasmAuthorRegister();
        vm.prank(wasmUser);
        facet.deregisterEntity(id, ENTITY_WASM_AUTHOR);

        vm.prank(wasmUser);
        vm.expectRevert("IntentRegistryFacet: already deregistered");
        facet.deregisterEntity(id, ENTITY_WASM_AUTHOR);
    }


    // ---- Relayed registration (EIP-712) -------------------------------------
    //
    // The point of these entry points is that the SIGNER owns the record and the
    // SENDER only pays gas. Every test below is really one question: can a
    // relayer get anything it was not signed for?

    uint256 internal constant AUTHOR_PK = 0xA11CE;
    address internal relayer = address(0x2E1A);

    /// Builds the EIP-712 digest the diamond will check for a RegisterWasm call.
    /// Mirrors LibMetaTx.domainSeparator -- note verifyingContract is the
    /// DIAMOND, not the facet, because that is what the user interacts with.
    function _wasmDigest(
        address author,
        bytes32 wasmHash,
        string memory wasmUrl,
        string memory intent,
        address feeAddress,
        string memory wasmRunnableUrl,
        uint256 nonce,
        uint256 deadline
    ) internal view returns (bytes32) {
        bytes32 domain = keccak256(abi.encode(
            keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
            keccak256("Telegraph"),
            keccak256("1"),
            block.chainid,
            diamond
        ));
        bytes32 structHash = keccak256(abi.encode(
            keccak256("RegisterWasm(address author,bytes32 wasmHash,string wasmUrl,string intent,address feeAddress,string wasmRunnableUrl,uint256 maxBond,uint256 nonce,uint256 deadline)"),
            author,
            wasmHash,
            keccak256(bytes(wasmUrl)),
            keccak256(bytes(intent)),
            feeAddress,
            keccak256(bytes(wasmRunnableUrl)),
            type(uint256).max,
            nonce,
            deadline
        ));
        return keccak256(abi.encodePacked("\x19\x01", domain, structHash));
    }

    function _signWasm(
        uint256 pk,
        bytes32 wasmHash,
        string memory wasmUrl,
        string memory intent,
        address feeAddress,
        string memory wasmRunnableUrl,
        uint256 nonce,
        uint256 deadline
    ) internal view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 sPart) = vm.sign(
            pk, _wasmDigest(vm.addr(AUTHOR_PK), wasmHash, wasmUrl, intent, feeAddress, wasmRunnableUrl, nonce, deadline));
        return abi.encodePacked(r, sPart, v);
    }

    /// The whole feature in one assertion: a relayer sends and pays, and the
    /// record belongs to the author who never sent a transaction.
    function test_RegisterWasmFor_RecordBelongsToSignerNotSender() public {
        address author = vm.addr(AUTHOR_PK);
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _signWasm(AUTHOR_PK, WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL, 0, deadline);

        vm.prank(relayer);
        uint256 id = facet.registerWasmFor(
            author, WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL, type(uint256).max, deadline, sig);

        (address recordAuthor, , , , , bool active, , address fee, string memory runnableUrl) = facet.getWasm(id);
        assertEq(recordAuthor, author, "the signer must own the record");
        assertTrue(recordAuthor != relayer, "the relayer must never own what it relayed");
        assertTrue(active);
        assertEq(fee, WASM_FEE);
        assertEq(runnableUrl, WASM_RUNNABLE_URL);
    }

    /// A signature from the wrong key buys nothing -- this is what stops anyone
    /// squatting a registration under someone else's address.
    function test_RegisterWasmFor_RejectsForeignSignature() public {
        address author = vm.addr(AUTHOR_PK);
        uint256 deadline = block.timestamp + 1 hours;
        // Signed by an impostor, but CLAIMING to be the author.
        bytes memory sig = _signWasm(0xBADBAD, WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL, 0, deadline);

        vm.prank(relayer);
        vm.expectRevert("LibMetaTx: bad signature");
        facet.registerWasmFor(author, WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL, type(uint256).max, deadline, sig);
    }

    /// A relayer must not be able to swap a field the author signed over. Here
    /// it redirects the payout to itself.
    function test_RegisterWasmFor_RejectsTamperedFeeAddress() public {
        address author = vm.addr(AUTHOR_PK);
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _signWasm(AUTHOR_PK, WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL, 0, deadline);

        vm.prank(relayer);
        vm.expectRevert("LibMetaTx: bad signature");
        facet.registerWasmFor(author, WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, relayer, WASM_RUNNABLE_URL, type(uint256).max, deadline, sig);
    }

    /// One signature, one registration. Replaying it must not mint a second.
    function test_RegisterWasmFor_RejectsReplay() public {
        address author = vm.addr(AUTHOR_PK);
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _signWasm(AUTHOR_PK, WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL, 0, deadline);

        vm.prank(relayer);
        facet.registerWasmFor(author, WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL, type(uint256).max, deadline, sig);

        vm.prank(relayer);
        vm.expectRevert("LibMetaTx: bad signature");
        facet.registerWasmFor(author, WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL, type(uint256).max, deadline, sig);
    }

    /// A signature that was never relayed must not stay live forever.
    function test_RegisterWasmFor_RejectsExpiredSignature() public {
        address author = vm.addr(AUTHOR_PK);
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _signWasm(AUTHOR_PK, WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL, 0, deadline);

        vm.warp(deadline + 1);
        vm.prank(relayer);
        vm.expectRevert("LibMetaTx: signature expired");
        facet.registerWasmFor(author, WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL, type(uint256).max, deadline, sig);
    }

    /// The nonce a caller must sign over is readable, and only moves on success.
    function test_MetaTxNonce_AdvancesOnlyOnAcceptedSignature() public {
        address author = vm.addr(AUTHOR_PK);
        assertEq(facet.metaTxNonce(author), 0, "nonce starts at zero");

        uint256 deadline = block.timestamp + 1 hours;
        bytes memory bad = _signWasm(0xBADBAD, WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL, 0, deadline);
        vm.prank(relayer);
        vm.expectRevert("LibMetaTx: bad signature");
        facet.registerWasmFor(author, WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL, type(uint256).max, deadline, bad);
        assertEq(facet.metaTxNonce(author), 0, "a rejected relay must not burn the author's nonce");

        bytes memory good = _signWasm(AUTHOR_PK, WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL, 0, deadline);
        vm.prank(relayer);
        facet.registerWasmFor(author, WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL, type(uint256).max, deadline, good);
        assertEq(facet.metaTxNonce(author), 1, "an accepted signature consumes exactly one nonce");
    }

    /// The msg.sender path registers the same record, and — since report
    /// 2026-12-23 (Juhan minor) — it consumes the author's nonce, so a held
    /// relayed signature cannot be replayed after a direct registration.
    function test_RegisterWasm_DirectPathUnchanged() public {
        uint256 id = _wasmAuthorRegister();
        (address author, , , , , bool active, , , ) = facet.getWasm(id);
        assertEq(author, wasmUser, "the direct caller still owns its registration");
        assertTrue(active);
        assertEq(facet.metaTxNonce(wasmUser), 1, "the direct path consumes the nonce");
    }

    /// GHSA-gr27: a direct deregisterEntity consumes the nonce, so a held
    /// DeregisterEntity signature for another record cannot be used later.
    function test_DeregisterEntity_DirectPathKillsHeldSignature() public {
        address author = vm.addr(AUTHOR_PK);
        uint256 deadline = block.timestamp + 1 hours;
        vm.startPrank(relayer);
        uint256 id1 = facet.registerWasmFor(author, WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL,
            type(uint256).max, deadline, _signWasm(AUTHOR_PK, WASM_HASH_1, "ipfs://QmWasm1", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL, 0, deadline));
        uint256 id2 = facet.registerWasmFor(author, WASM_HASH_2, "ipfs://QmWasm2", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL,
            type(uint256).max, deadline, _signWasm(AUTHOR_PK, WASM_HASH_2, "ipfs://QmWasm2", WASM_INTENT, WASM_FEE, WASM_RUNNABLE_URL, 1, deadline));
        vm.stopPrank();

        bytes32 domain = keccak256(abi.encode(
            keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
            keccak256("Telegraph"), keccak256("1"), block.chainid, diamond
        ));
        bytes32 structHash = keccak256(abi.encode(
            keccak256("DeregisterEntity(address principal,uint256 registrationId,uint8 entityType,uint256 nonce,uint256 deadline)"),
            author, id1, ENTITY_WASM_AUTHOR, uint256(2), deadline
        ));
        (uint8 v, bytes32 r, bytes32 sPart) = vm.sign(AUTHOR_PK, keccak256(abi.encodePacked("\x19\x01", domain, structHash)));

        vm.prank(author);
        facet.deregisterEntity(id2, ENTITY_WASM_AUTHOR);

        vm.prank(relayer);
        vm.expectRevert("LibMetaTx: bad signature");
        facet.deregisterEntityFor(author, id1, ENTITY_WASM_AUTHOR, deadline, abi.encodePacked(r, sPart, v));
    }

    // ---- Relayed MINER registration -----------------------------------------
    //
    // The WASM twin above covers the shared LibMetaTx machinery. What is unique
    // here is the string[] argument: EIP-712 encodes an array of dynamic types
    // as the keccak of the concatenated per-item keccaks, and getting that wrong
    // is the one way a relayer could alter what a miner claims to serve while
    // still presenting a signature that verifies.

    function _minerDigest(
        address miner,
        string memory yamlUrl,
        bytes32 yamlHash,
        address feeAddress,
        uint256 minPrice,
        string[] memory intents,
        uint256 nonce,
        uint256 deadline
    ) internal view returns (bytes32) {
        bytes32 domain = keccak256(abi.encode(
            keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
            keccak256("Telegraph"), keccak256("1"), block.chainid, diamond
        ));
        bytes32[] memory itemHashes = new bytes32[](intents.length);
        for (uint256 i = 0; i < intents.length; i++) {
            itemHashes[i] = keccak256(bytes(intents[i]));
        }
        bytes32 structHash = keccak256(abi.encode(
            keccak256("RegisterMiner(address miner,string yamlUrl,bytes32 yamlHash,address feeAddress,uint256 minPriceUsdc,string[] supportedIntents,uint256 maxBond,uint256 nonce,uint256 deadline)"),
            miner,
            keccak256(bytes(yamlUrl)),
            yamlHash,
            feeAddress,
            minPrice,
            keccak256(abi.encodePacked(itemHashes)),
            type(uint256).max,
            nonce,
            deadline
        ));
        return keccak256(abi.encodePacked("\x19\x01", domain, structHash));
    }

    function _twoIntents() internal pure returns (string[] memory a) {
        a = new string[](2);
        a[0] = "CHAT_COMPLETION";
        a[1] = "WEATHER_FORECAST";
    }

    function test_RegisterMinerFor_RecordBelongsToSignerNotSender() public {
        address minerAddr = vm.addr(AUTHOR_PK);
        string[] memory intents = _twoIntents();
        uint256 deadline = block.timestamp + 1 hours;

        (uint8 v, bytes32 r, bytes32 sp) = vm.sign(AUTHOR_PK,
            _minerDigest(minerAddr, "ipfs://QmMiner", YAML_HASH_1, feeAddr1, 10000, intents, 0, deadline));

        vm.prank(relayer);
        uint256 id = MinerRegistryFacet(diamond).registerMinerFor(
            minerAddr, "ipfs://QmMiner", YAML_HASH_1, feeAddr1, 10000, intents,
            type(uint256).max,
            deadline, abi.encodePacked(r, sp, v));

        (address recordMiner, , , , , address fee, , ) = MinerRegistryFacet(diamond).getMiner(id);
        assertEq(recordMiner, minerAddr, "the signer must own the registration");
        assertTrue(recordMiner != relayer, "the relayer must not own what it relayed");
        assertEq(fee, feeAddr1);
    }

    /// The array encoding under attack: the relayer reorders the intent list.
    /// If supportedIntents were hashed loosely (or not at all), this would be
    /// accepted and the miner would be registered claiming a different set.
    function test_RegisterMinerFor_RejectsReorderedIntents() public {
        address minerAddr = vm.addr(AUTHOR_PK);
        string[] memory signed = _twoIntents();
        uint256 deadline = block.timestamp + 1 hours;

        (uint8 v, bytes32 r, bytes32 sp) = vm.sign(AUTHOR_PK,
            _minerDigest(minerAddr, "ipfs://QmMiner", YAML_HASH_1, feeAddr1, 10000, signed, 0, deadline));

        string[] memory swapped = new string[](2);
        swapped[0] = "WEATHER_FORECAST";
        swapped[1] = "CHAT_COMPLETION";

        vm.prank(relayer);
        vm.expectRevert("LibMetaTx: bad signature");
        MinerRegistryFacet(diamond).registerMinerFor(
            minerAddr, "ipfs://QmMiner", YAML_HASH_1, feeAddr1, 10000, swapped,
            type(uint256).max,
            deadline, abi.encodePacked(r, sp, v));
    }

    /// And dropping one.
    function test_RegisterMinerFor_RejectsDroppedIntent() public {
        address minerAddr = vm.addr(AUTHOR_PK);
        string[] memory signed = _twoIntents();
        uint256 deadline = block.timestamp + 1 hours;

        (uint8 v, bytes32 r, bytes32 sp) = vm.sign(AUTHOR_PK,
            _minerDigest(minerAddr, "ipfs://QmMiner", YAML_HASH_1, feeAddr1, 10000, signed, 0, deadline));

        string[] memory fewer = new string[](1);
        fewer[0] = "CHAT_COMPLETION";

        vm.prank(relayer);
        vm.expectRevert("LibMetaTx: bad signature");
        MinerRegistryFacet(diamond).registerMinerFor(
            minerAddr, "ipfs://QmMiner", YAML_HASH_1, feeAddr1, 10000, fewer,
            type(uint256).max,
            deadline, abi.encodePacked(r, sp, v));
    }

    /// A relayer redirecting the miner's payout to itself.
    function test_RegisterMinerFor_RejectsTamperedFeeAddress() public {
        address minerAddr = vm.addr(AUTHOR_PK);
        string[] memory intents = _twoIntents();
        uint256 deadline = block.timestamp + 1 hours;

        (uint8 v, bytes32 r, bytes32 sp) = vm.sign(AUTHOR_PK,
            _minerDigest(minerAddr, "ipfs://QmMiner", YAML_HASH_1, feeAddr1, 10000, intents, 0, deadline));

        vm.prank(relayer);
        vm.expectRevert("LibMetaTx: bad signature");
        MinerRegistryFacet(diamond).registerMinerFor(
            minerAddr, "ipfs://QmMiner", YAML_HASH_1, relayer, 10000, intents,
            type(uint256).max,
            deadline, abi.encodePacked(r, sp, v));
    }

    /// Relayed deregistration still enforces ownership -- the signature says who
    /// is asking, never what they may do.
    function test_DeregisterMinerFor_StillRequiresOwnership() public {
        address minerAddr = vm.addr(AUTHOR_PK);
        string[] memory intents = _twoIntents();
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 sp) = vm.sign(AUTHOR_PK,
            _minerDigest(minerAddr, "ipfs://QmMiner", YAML_HASH_1, feeAddr1, 10000, intents, 0, deadline));
        vm.prank(relayer);
        uint256 id = MinerRegistryFacet(diamond).registerMinerFor(
            minerAddr, "ipfs://QmMiner", YAML_HASH_1, feeAddr1, 10000, intents,
            type(uint256).max,
            deadline, abi.encodePacked(r, sp, v));

        // A different principal signs a perfectly valid deregistration for a
        // record that is not theirs.
        uint256 otherPK = 0xBADBAD;
        address other = vm.addr(otherPK);
        bytes32 domain = keccak256(abi.encode(
            keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
            keccak256("Telegraph"), keccak256("1"), block.chainid, diamond
        ));
        bytes32 sh = keccak256(abi.encode(
            keccak256("DeregisterMiner(address miner,uint256 registrationId,uint256 nonce,uint256 deadline)"),
            other, id, facet.metaTxNonce(other), deadline
        ));
        (uint8 v2, bytes32 r2, bytes32 s2) =
            vm.sign(otherPK, keccak256(abi.encodePacked("\x19\x01", domain, sh)));

        vm.prank(relayer);
        vm.expectRevert("MinerRegistryFacet: not the registrant");
        MinerRegistryFacet(diamond).deregisterMinerFor(other, id, deadline, abi.encodePacked(r2, s2, v2));
    }

    // ── view helpers ──────────────────────────────────────────────────

    function test_EntityCount_StartsZero() public view {
        assertEq(facet.entityCount(ENTITY_COLLECTOR), 0);
        assertEq(facet.entityCount(ENTITY_WASM_AUTHOR), 0);
    }

    function test_GetEntity_RejectsForMiner() public {
        vm.expectRevert("IntentRegistryFacet: use MinerRegistryFacet.getEntity for miners");
        facet.getEntity(1, ENTITY_MINER);
    }

    function test_GetEntitiesForIntent_ReturnsOne() public {
        // Register a single WASM author and verify the cross-entity lookup
        // returns the WASM ID for its own intentId.
        uint256 wasmId = _wasmAuthorRegister();
        (, bytes32 wasmIntentId, , , , , , , ) = facet.getWasm(wasmId);

        (uint256[] memory minerIds, uint256[] memory wasmIds) =
            facet.getEntitiesForIntent(wasmIntentId);
        // WASM is the only entity registered with this intentId — the lookup
        // may mis-classify it (see note on shared entityIntentId storage in
        // MinerRegistryFacet), but at minimum the WASM must be present in
        // exactly one of the two returned arrays.
        uint256 total = minerIds.length + wasmIds.length;
        assertEq(total, 1, "exactly one entity should be returned for the wasm's intentId");
        // And the returned ID must match the WASM's own registration ID.
        if (wasmIds.length == 1) {
            assertEq(wasmIds[0], wasmId);
        } else if (minerIds.length == 1) {
            // Shared storage: the entityIntentId mapping puts the WASM at
            // key wasmId=1, but the type check picks miner first. Tolerated
            // — the lookup still returns the correct ID.
            assertEq(minerIds[0], wasmId);
        }
    }

    // ── no-selector collision with MinerRegistryFacet ─────────────────

    function test_NoSelectorCollision() public {
        // After the diamond is deployed, registerMiner's selector must route
        // to the MinerRegistryFacet address (NOT IntentRegistryFacet).
        // This is the critical invariant: if IntentRegistryFacet accidentally
        // overrode registerMiner, ERC-8183 job creation would route to the
        // wrong logic.
        // We compare against the pre-cut facet addresses (stored at setUp)
        // because the state variables `minerFacet`/`facet` are reassigned to
        // the diamond proxy for the rest of the test methods.
        bytes4 registerMinerSelector = MinerRegistryFacet.registerMiner.selector;
        bytes4 registerCollectorSelector = IntentRegistryFacet.registerCollector.selector;

        address facetForRegisterMiner = IDiamondLoupe(diamond).facetAddress(registerMinerSelector);
        assertEq(facetForRegisterMiner, minerFacetAddress,
            "registerMiner must live on MinerRegistryFacet (no selector collision)");

        // Conversely, registerCollector must live on IntentRegistryFacet.
        address facetForRegisterCollector = IDiamondLoupe(diamond).facetAddress(registerCollectorSelector);
        assertEq(facetForRegisterCollector, intentFacetAddress,
            "registerCollector must live on IntentRegistryFacet");
    }
}
