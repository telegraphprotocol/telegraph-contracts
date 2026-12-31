// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";
import "../evm/facets/AdminImportFacet.sol";
import "../script/AdminImport.s.sol";
import "../script/DeployProd.s.sol";

/// AdminImportFacet: the owner copies WASM and miner registrations under new
/// ids through the public paths' own code, paying the bonds, until it closes.
contract AdminImportFacetTest is FlywheelFixture {
    address internal author = address(0xA07);
    address internal authorFee = address(0xFEE);
    address internal stranger = address(0xBAD);
    address internal minerOwner = address(0x111);
    string internal constant PREFIX = "IMPORT_TEST";

    function setUp() public override {
        super.setUp();
        _cutMinerRegistry(false); // the migration stays open; tests close it where needed
        _cutIntentRegistry();
        MinerRegistryFacet(diamond).addPrefix(PREFIX, 3);
        // Views the fixture does not route.
        IDiamondCut.FacetCut[] memory views = new IDiamondCut.FacetCut[](3);
        bytes4[] memory s = new bytes4[](1);
        s[0] = IntentRegistryFacet.entityCount.selector;
        views[0] = IDiamondCut.FacetCut(address(new IntentRegistryFacet()), IDiamondCut.FacetCutAction.Add, s);
        s = new bytes4[](1);
        s[0] = MinerRegistryFacet.minerCount.selector;
        views[1] = IDiamondCut.FacetCut(address(new MinerRegistryFacet()), IDiamondCut.FacetCutAction.Add, s);
        s = new bytes4[](1);
        s[0] = ViewFacet.usdcToken.selector;
        views[2] = IDiamondCut.FacetCut(address(new ViewFacet()), IDiamondCut.FacetCutAction.Add, s);
        IDiamondCut(diamond).diamondCut(views, address(0), "");
        IDiamondCut(diamond)
            .diamondCut(new AdminImport().addOnlyCut(diamond, address(new AdminImportFacet())), address(0), "");
        IntentRegistryFacet(diamond).setEntityBonds(5e6, 1e6);
    }

    function _imp() internal view returns (AdminImportFacet) {
        return AdminImportFacet(diamond);
    }

    function _fund(address who) internal {
        usdc.mint(who, 100e6);
        vm.prank(who);
        usdc.approve(diamond, type(uint256).max);
    }

    function _wasm(bytes32 h) internal pure returns (AdminImportFacet.WasmImport memory) {
        return
            AdminImportFacet.WasmImport(address(0xA07), h, "ipfs://w", PREFIX, address(0xFEE), "https://run.example/w");
    }

    function _one(AdminImportFacet.WasmImport memory w) internal pure returns (AdminImportFacet.WasmImport[] memory a) {
        a = new AdminImportFacet.WasmImport[](1);
        a[0] = w;
    }

    function _miners(bytes32 yamlHash) internal pure returns (LibMigrationOps.MinerImport[] memory a) {
        string[] memory intents = new string[](1);
        intents[0] = "WEATHER_CHECK";
        a = new LibMigrationOps.MinerImport[](1);
        a[0] = LibMigrationOps.MinerImport(
            0, address(0x111), "https://example.com/m.yaml", yamlHash, address(0xFEE), 10_000, intents
        );
    }

    /// Every field of WASM `id` is `w`'s, active, holding `bond`.
    function _assertRecord(uint256 id, AdminImportFacet.WasmImport memory w, uint256 bond) internal view {
        (
            address au,
            bytes32 iid,
            bytes32 h,
            string memory url,
            string memory intent,
            bool active,
            uint256 b,
            address fee,
            string memory run
        ) = IntentRegistryFacet(diamond).getWasm(id);
        assertEq(au, w.author, "author");
        assertEq(iid, keccak256(bytes(w.intent)), "intentId");
        assertEq(h, w.wasmHash, "hash");
        assertEq(url, w.wasmUrl, "url");
        assertEq(intent, w.intent, "intent");
        assertTrue(active, "active");
        assertEq(b, bond, "bond");
        assertEq(fee, w.feeAddress, "fee");
        assertEq(run, w.wasmRunnableUrl, "runnable url");
    }

    function test_onlyTheOwner() public {
        LibMigrationOps.MinerImport[] memory m = _miners(keccak256("m"));
        vm.startPrank(stranger);
        vm.expectRevert("not the owner");
        _imp().importWasms(_one(_wasm(keccak256("a"))));
        vm.expectRevert("not the owner");
        _imp().importMinersAdmin(m);
        vm.expectRevert("not the owner");
        _imp().closeAdminImport();
        vm.stopPrank();
        assertTrue(_imp().adminImportOpen());
    }

    function test_importWasms_keepsTheAuthorAndTheAdminPaysTheBond() public {
        MinerRegistryFacet(diamond).closeMigration(); // bonds start when the migration closes
        _fund(address(this));
        uint256 paid0 = usdc.balanceOf(address(this));
        uint256 owed0 = TreasuryFacet(diamond).obligations(address(usdc));
        AdminImportFacet.WasmImport[] memory a = new AdminImportFacet.WasmImport[](2);
        a[0] = _wasm(keccak256("a"));
        a[1] = _wasm(keccak256("b"));
        a[1].wasmUrl = "ipfs://b";
        _imp().importWasms(a);

        assertEq(IntentRegistryFacet(diamond).entityCount(2), 2, "the next free ids");
        _assertRecord(1, a[0], 5e6);
        _assertRecord(2, a[1], 5e6);
        assertEq(paid0 - usdc.balanceOf(address(this)), 10e6, "the admin paid both bonds");
        assertEq(usdc.balanceOf(author), 0, "the author paid nothing");
        assertEq(TreasuryFacet(diamond).obligations(address(usdc)), owed0 + 10e6, "both bonds are owed");
        (uint64 adapterUsd,,,) = IntentRegistryFacet(diamond).entityBonds();
        assertEq(adapterUsd, 5e6, "the adapter bond is set back");

        // The bond is the author's: deregistering releases it to them.
        vm.prank(author);
        IntentRegistryFacet(diamond).deregisterEntity(1, 2);
        (uint256 released,) = MinerRegistryFacet(diamond).releasedMinerBond(author);
        assertEq(released, 5e6);
    }

    function test_importWasms_emitsTheRegistrationEvents() public {
        MinerRegistryFacet(diamond).closeMigration(); // bonds start when the migration closes
        _fund(address(this));
        AdminImportFacet.WasmImport memory w = _wasm(keccak256("a"));
        vm.expectEmit(true, true, true, true, diamond);
        emit LibEntityRegistryOps.IntentRegistered(1, author, 2, keccak256(bytes(PREFIX)), w.wasmUrl, w.wasmHash);
        vm.expectEmit(true, true, true, true, diamond);
        emit LibEntityRegistryOps.WasmRegistered(
            1, author, keccak256(bytes(PREFIX)), PREFIX, w.wasmHash, w.wasmUrl, authorFee, w.wasmRunnableUrl
        );
        vm.expectEmit(true, true, true, true, diamond);
        emit AdminImportFacet.EntityBondPosted(address(this), 1, 5e6);
        _imp().importWasms(_one(w));
    }

    /// A public registration after an import still charges its author.
    function test_importWasms_leavesThePublicBondInPlace() public {
        _fund(address(this));
        _imp().importWasms(_one(_wasm(keccak256("a"))));
        _fund(author);
        vm.prank(author);
        uint256 id = IntentRegistryFacet(diamond)
            .registerWasm(keccak256("z"), "ipfs://z", PREFIX, author, "https://run.example/z");
        assertEq(id, 2);
        assertEq(usdc.balanceOf(author), 100e6 - 5e6);
    }

    function test_importWasms_noBondWhenTheAdapterBondIsZero() public {
        IntentRegistryFacet(diamond).setEntityBonds(0, 1e6);
        _imp().importWasms(_one(_wasm(keccak256("a")))); // the admin holds and approved nothing
        _assertRecord(1, _wasm(keccak256("a")), 0);
    }

    function test_importWasms_rejectsADuplicateHash() public {
        _fund(address(this));
        _imp().importWasms(_one(_wasm(keccak256("a"))));
        vm.expectRevert("IntentRegistryFacet: duplicate wasm hash");
        _imp().importWasms(_one(_wasm(keccak256("a"))));

        // One the public path registered.
        _fund(author);
        vm.prank(author);
        IntentRegistryFacet(diamond).registerWasm(keccak256("b"), "ipfs://b", PREFIX, author, "https://run.example/b");
        vm.expectRevert("IntentRegistryFacet: duplicate wasm hash");
        _imp().importWasms(_one(_wasm(keccak256("b"))));

        // Twice in one batch.
        AdminImportFacet.WasmImport[] memory two = new AdminImportFacet.WasmImport[](2);
        two[0] = _wasm(keccak256("c"));
        two[1] = _wasm(keccak256("c"));
        vm.expectRevert("IntentRegistryFacet: duplicate wasm hash");
        _imp().importWasms(two);
    }

    function test_importWasms_runsTheRegistrationChecks() public {
        _fund(address(this));
        AdminImportFacet.WasmImport memory w = _wasm(keccak256("a"));
        w.intent = "IMPORT_TEST_SUB"; // an intent, not a prefix
        vm.expectRevert("IntentRegistryFacet: not a registered prefix");
        _imp().importWasms(_one(w));

        w = _wasm(keccak256("a"));
        w.author = address(0);
        vm.expectRevert("zero author");
        _imp().importWasms(_one(w));

        w = _wasm(keccak256("a"));
        w.feeAddress = address(0);
        vm.expectRevert("IntentRegistryFacet: zero fee address");
        _imp().importWasms(_one(w));

        w = _wasm(keccak256("a"));
        w.wasmRunnableUrl = "";
        vm.expectRevert("IntentRegistryFacet: empty runnable URL");
        _imp().importWasms(_one(w));

        w = _wasm(bytes32(0));
        vm.expectRevert("IntentRegistryFacet: empty hash");
        _imp().importWasms(_one(w));

        w = _wasm(keccak256("a"));
        w.wasmUrl = "";
        vm.expectRevert("IntentRegistryFacet: empty URL");
        _imp().importWasms(_one(w));

        assertEq(IntentRegistryFacet(diamond).entityCount(2), 0);
    }

    /// USDC is owed (a $5 bond), so setUSDCToken refuses. forceSetUSDCToken
    /// switches once the diamond holds the new token for it; the old token is
    /// then owed nothing and goes back with rescueERC20, and the bond is paid
    /// out in the new one.
    function test_forceSetUSDCToken_switchesWhileOwedAndTheOldTokenGoesBack() public {
        MinerRegistryFacet(diamond).closeMigration(); // bonds start when the migration closes
        _fund(address(this));
        _imp().importWasms(_one(_wasm(keccak256("a"))));
        uint256 owed = TreasuryFacet(diamond).obligations(address(usdc));
        assertGe(owed, 5e6);
        SimpleERC20 mock = new SimpleERC20("Mock USDC", "USDC", 6);
        vm.expectRevert("USDC owed: the token cannot change");
        LedgerFacet(diamond).setUSDCToken(address(mock));

        mock.mint(diamond, owed);
        vm.expectEmit(true, true, false, false, diamond);
        emit AdminImportFacet.USDCTokenSet(address(usdc), address(mock));
        _imp().forceSetUSDCToken(address(mock));
        assertEq(ViewFacet(diamond).usdcToken(), address(mock));
        assertEq(TreasuryFacet(diamond).obligations(address(mock)), owed, "the same amount, owed in the new token");
        assertEq(TreasuryFacet(diamond).obligations(address(usdc)), 0);

        uint256 old = usdc.balanceOf(diamond);
        TreasuryFacet(diamond).rescueERC20(address(usdc), treasury, old);
        assertEq(usdc.balanceOf(diamond), 0);
        assertEq(usdc.balanceOf(treasury), old);

        vm.prank(author);
        IntentRegistryFacet(diamond).deregisterEntity(1, 2);
        vm.prank(author);
        MinerRegistryFacet(diamond).withdrawMinerBond();
        assertEq(mock.balanceOf(author), 5e6, "the bond comes back in the new token");
    }

    function test_forceSetUSDCToken_refusesAShortBalance() public {
        MinerRegistryFacet(diamond).closeMigration(); // bonds start when the migration closes
        _fund(address(this));
        _imp().importWasms(_one(_wasm(keccak256("a"))));
        uint256 owed = TreasuryFacet(diamond).obligations(address(usdc));
        SimpleERC20 mock = new SimpleERC20("Mock USDC", "USDC", 6);
        mock.mint(diamond, owed - 1);
        vm.expectRevert("new token short of what is owed");
        _imp().forceSetUSDCToken(address(mock));
        mock.mint(diamond, 1);
        _imp().forceSetUSDCToken(address(mock));
        assertEq(ViewFacet(diamond).usdcToken(), address(mock));
    }

    function test_forceSetUSDCToken_ownerOnlyWhileOpen() public {
        SimpleERC20 mock = new SimpleERC20("Mock USDC", "USDC", 6);
        vm.prank(stranger);
        vm.expectRevert("not the owner");
        _imp().forceSetUSDCToken(address(mock));
        vm.expectRevert("zero address");
        _imp().forceSetUSDCToken(address(0));
        _imp().closeAdminImport();
        vm.expectRevert("admin import closed");
        _imp().forceSetUSDCToken(address(mock));
        assertEq(ViewFacet(diamond).usdcToken(), address(usdc));
    }

    function test_closeAdminImport_endsBothImportsForGood() public {
        LibMigrationOps.MinerImport[] memory m = _miners(keccak256("m"));
        vm.expectEmit(false, false, false, false, diamond);
        emit AdminImportFacet.AdminImportClosed();
        _imp().closeAdminImport();
        assertFalse(_imp().adminImportOpen());

        vm.expectRevert("admin import closed");
        _imp().importWasms(_one(_wasm(keccak256("a"))));
        vm.expectRevert("admin import closed");
        _imp().importMinersAdmin(m);
        vm.expectRevert("admin import closed");
        _imp().closeAdminImport();
    }

    /// New ids only: an id above the counter would skip ids, or at 2^256-1 end miner registration.
    function test_importMinersAdmin_takesOnlyNewIds() public {
        LibMigrationOps.MinerImport[] memory m = _miners(keccak256("m"));
        m[0].registrationId = 5;
        vm.expectRevert("new ids only");
        _imp().importMinersAdmin(m);
        m[0].registrationId = 0;
        m[0].miner = address(0);
        vm.expectRevert("zero owner");
        _imp().importMinersAdmin(m);
        assertEq(MinerRegistryFacet(diamond).minerCount(), 0);
    }

    function test_importMinersAdmin_worksWithTheMigrationOpenOrClosed() public {
        _setGenesisBond();
        _fund(address(this));
        uint256 paid0 = usdc.balanceOf(address(this));
        assertTrue(MinerRegistryFacet(diamond).migrationOpen());
        _imp().importMinersAdmin(_miners(keccak256("m1")));
        assertEq(MinerRegistryFacet(diamond).minerCount(), 1);
        (address m1,,, bool a1,,,,) = MinerRegistryFacet(diamond).getMiner(1);
        assertEq(m1, minerOwner);
        assertTrue(a1);

        MinerRegistryFacet(diamond).closeMigration();
        assertFalse(MinerRegistryFacet(diamond).migrationOpen());
        _imp().importMinersAdmin(_miners(keccak256("m2")));
        assertEq(MinerRegistryFacet(diamond).minerCount(), 2);
        (address m2,,, bool a2,,,,) = MinerRegistryFacet(diamond).getMiner(2);
        assertEq(m2, minerOwner);
        assertTrue(a2);

        // Only the one imported after the close is bonded, and the admin paid it.
        (uint256 intents, uint256 usd, uint256 held) = MinerRegistryFacet(diamond).minerBondOf(minerOwner);
        assertEq(intents, 1);
        assertEq(usd, 1e6);
        assertEq(held, 1e6);
        assertEq(paid0 - usdc.balanceOf(address(this)), 1e6);
        assertEq(usdc.balanceOf(minerOwner), 0);

        // The owner controls the copy.
        vm.prank(minerOwner);
        MinerRegistryFacet(diamond).deregisterMiner(2);
    }
}

contract ProdDiamondForImport is DeployProd {
    function deploy(address admin) external returns (address) {
        bytes memory init = abi.encodeWithSelector(
            AdminFacet.initializeDiamond.selector, "Ethereum", 1, "Telegraph", "MSG", address(0), 0
        );
        return _deployDiamond(_deployFacetsAndBuildCuts(), admin, init);
    }
}

/// On the diamond DeployProd builds, the cut only Adds: none of the facet's
/// selectors is routed before, and every routed one still goes where it went.
contract AdminImportCutTest is Test {
    function test_cutOnlyAddsSelectors() public {
        address admin = address(0xAD31);
        address diamond = new ProdDiamondForImport().deploy(admin);
        AdminImport script = new AdminImport();
        IDiamondLoupe loupe = IDiamondLoupe(diamond);
        IDiamondLoupe.Facet[] memory before = loupe.facets();
        bytes4[] memory added = script.selectors();
        for (uint256 i = 0; i < added.length; i++) {
            assertEq(loupe.facetAddress(added[i]), address(0), "a new selector is routed already");
        }

        address facet = address(new AdminImportFacet());
        IDiamondCut.FacetCut[] memory cut = script.addOnlyCut(diamond, facet);
        vm.prank(admin);
        IDiamondCut(diamond).diamondCut(cut, address(0), "");

        uint256 n;
        for (uint256 f = 0; f < before.length; f++) {
            for (uint256 j = 0; j < before[f].functionSelectors.length; j++) {
                assertEq(loupe.facetAddress(before[f].functionSelectors[j]), before[f].facetAddress, "a route moved");
                n++;
            }
        }
        for (uint256 i = 0; i < added.length; i++) {
            assertEq(loupe.facetAddress(added[i]), facet);
        }
        assertEq(loupe.facets().length, before.length + 1);
        assertEq(loupe.facetFunctionSelectors(facet).length, 5);
        assertGt(n, 100);
        assertTrue(AdminImportFacet(diamond).adminImportOpen(), "open by default");

        vm.expectRevert("AdminImport: selector already routed");
        script.addOnlyCut(diamond, facet);
    }
}
