// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import "forge-std/Test.sol";
import "../script/UpgradeDiamond.s.sol";
import "../script/AdminImport.s.sol";

/// A loupe that answers from a list of routes (the live snapshot).
contract SnapshotLoupe {
    mapping(bytes4 => address) public facetAddress;
    address[] internal addrs;
    mapping(address => bytes4[]) internal sels;

    function route(bytes4 s, address f) external {
        require(facetAddress[s] == address(0), "SnapshotLoupe: routed twice");
        if (sels[f].length == 0) addrs.push(f);
        sels[f].push(s);
        facetAddress[s] = f;
    }

    function facets() external view returns (IDiamondLoupe.Facet[] memory fs) {
        fs = new IDiamondLoupe.Facet[](addrs.length);
        for (uint256 i = 0; i < addrs.length; i++) {
            fs[i] = IDiamondLoupe.Facet(addrs[i], sels[addrs[i]]);
        }
    }
}

/// Seats a profile as code from before the used-key map did.
contract SeatSeeder {
    function seed(address manager, bytes calldata blsPubkey) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        ds.validatorsByManager[manager].blsPubkey = blsPubkey;
        ds.validatorList.push(manager);
    }
}

contract PlanHarness is UpgradeDiamond {
    function plan(address diamond, bool dry)
        external
        returns (Want[] memory want, IDiamondCut.FacetCut[][] memory cuts)
    {
        want = _deployAll(diamond, dry);
        cuts = _planAll(diamond, want);
    }

    function pauseCall(address diamond) external view returns (bytes memory) {
        return _pauseCall(diamond);
    }

    function upgradeAs(address diamond, address sender) external {
        _upgrade(diamond, false, 0, sender, address(0));
    }

    function fresh(address owner) external returns (address) {
        bytes memory init = abi.encodeWithSelector(
            AdminFacet.initializeDiamond.selector, "Ethereum", 1, "Telegraph", "MSG", address(0), 0
        );
        return _deployDiamond(_deployFacetsAndBuildCuts(), owner, init);
    }
}

/// UpgradeDiamond against the live Sepolia diamond's routes (29-30 Nov): it
/// used to stop on AdminImportFacet's 5 selectors. It must plan all three cuts,
/// Replace every live selector (requalifyMiner onto MinerRegistryFacet,
/// AdminImportFacet onto a fresh copy), Add MinerLifecycleFacet's and Remove
/// only setPaused(bool), which pause()/unpause() replace.
contract UpgradeDiamondLivePlanTest is Test {
    bytes4 internal constant SET_PAUSED = 0x16c38b3c;
    string internal constant SNAPSHOT = "tests/fixtures/sepolia-diamond-facets.txt";
    address internal constant LIVE = 0x72a70e949362670Bf8bceAd24eFC5b8f950aa08b;
    uint256 internal constant SNAPSHOT_BLOCK = 12242780;
    address internal constant REQUALIFY_FACET = 0x49C208B5FB1c4D9C08F0F98a9547C45D7027e956;
    address internal constant ADMIN_IMPORT_FACET = 0x8461c5BE186BBa6b261145813d5DDBE9C64816be;

    PlanHarness internal h;
    bytes4[] internal liveSels;
    address[] internal liveFacets;

    // Per selector, from the plan: action + 1 (0: not in any cut), facet, cut.
    mapping(bytes4 => uint256) internal act;
    mapping(bytes4 => address) internal to;
    mapping(bytes4 => uint256) internal cutOf;

    function setUp() public {
        h = new PlanHarness();
        string[] memory lines = vm.split(vm.readFile(SNAPSHOT), "\n");
        for (uint256 i = 0; i < lines.length; i++) {
            bytes memory b = bytes(lines[i]);
            if (b.length == 0 || b[0] == "#") continue;
            string[] memory p = vm.split(lines[i], " ");
            liveSels.push(bytes4(vm.parseBytes(p[0])));
            liveFacets.push(vm.parseAddress(p[1]));
        }
        assertEq(liveSels.length, 280, "snapshot size");
    }

    function _snapshot() internal returns (SnapshotLoupe l) {
        l = new SnapshotLoupe();
        for (uint256 i = 0; i < liveSels.length; i++) {
            l.route(liveSels[i], liveFacets[i]);
        }
    }

    function test_livePlanReplacesAndRemovesOnlyDeclared() public {
        address d = address(_snapshot());
        (UpgradeDiamond.Want[] memory want, IDiamondCut.FacetCut[][] memory cuts) = h.plan(d, false);
        _checkLivePlan(want, cuts);
    }

    /// The dry run plans the same cuts (facets are address(1)).
    function test_liveDryRunPlansTheSameCounts() public {
        address d = address(_snapshot());
        (, IDiamondCut.FacetCut[][] memory real) = h.plan(d, false);
        (, IDiamondCut.FacetCut[][] memory dry) = h.plan(d, true);
        assertEq(real.length, dry.length);
        for (uint256 g = 0; g < real.length; g++) {
            assertEq(real[g].length, dry[g].length);
            for (uint256 i = 0; i < real[g].length; i++) {
                assertEq(uint8(real[g][i].action), uint8(dry[g][i].action));
                assertEq(
                    keccak256(abi.encode(real[g][i].functionSelectors)),
                    keccak256(abi.encode(dry[g][i].functionSelectors))
                );
            }
        }
    }

    /// Without the fix this stopped: "routed selector not in the code or REMOVED: 0xed9596e9".
    function test_adminImportSelectorsAreKnown() public view {
        bytes4[] memory a = FacetSelectors.getAdminImportSelectors();
        assertEq(a[0], bytes4(0xed9596e9));
        bytes4[] memory gone = h.removed();
        for (uint256 i = 0; i < a.length; i++) {
            for (uint256 j = 0; j < gone.length; j++) {
                assertTrue(a[i] != gone[j], "AdminImportFacet must not be Removed");
            }
        }
    }

    /// A diamond without AdminImportFacet (mainnet, a fresh DeployProd) never gets it.
    function test_neverAddsAdminImportFacet() public {
        address d = h.fresh(address(this));
        (UpgradeDiamond.Want[] memory want, IDiamondCut.FacetCut[][] memory cuts) = h.plan(d, false);
        assertEq(want[18].facet, address(0));
        assertEq(want[18].sels.length, 0);
        _index(cuts);
        bytes4[] memory a = FacetSelectors.getAdminImportSelectors();
        for (uint256 i = 0; i < a.length; i++) {
            assertEq(act[a[i]], 0, "AdminImportFacet selector in a cut");
        }
    }

    function test_partlyRoutedAdminImportStops() public {
        SnapshotLoupe l = new SnapshotLoupe();
        l.route(AdminImportFacet.adminImportOpen.selector, ADMIN_IMPORT_FACET);
        vm.expectRevert("UpgradeDiamond: AdminImportFacet is only partly routed");
        h.plan(address(l), true);
    }

    /// The whole upgrade() path on a diamond shaped like the live one: AdminImportFacet
    /// routed, requalifyMiner on its own facet, an ABI stub in the ERC-1967 slot.
    function test_upgradeOnALiveShapedDiamond() public {
        address owner = makeAddr("owner");
        address d = h.fresh(owner);
        address oldImport = address(new AdminImportFacet());
        address oldRequalify = address(new MinerRegistryFacet());
        IDiamondCut.FacetCut[] memory c = new AdminImport().addOnlyCut(d, oldImport);
        bytes4[] memory rq = new bytes4[](1);
        rq[0] = MinerRegistryFacet.requalifyMiner.selector;
        IDiamondCut.FacetCut[] memory c2 = new IDiamondCut.FacetCut[](1);
        c2[0] = IDiamondCut.FacetCut(oldRequalify, IDiamondCut.FacetCutAction.Replace, rq);
        vm.startPrank(owner);
        IDiamondCut(d).diamondCut(c, address(0), "");
        IDiamondCut(d).diamondCut(c2, address(0), "");
        vm.stopPrank();
        bytes32 stub = bytes32(uint256(uint160(address(0x55AD34542b7e924e34fD30b2663151343B40741c))));
        vm.store(d, EIP1967_IMPLEMENTATION_SLOT, stub);
        IDiamondLoupe.Facet[] memory before = IDiamondLoupe(d).facets();

        h.upgradeAs(d, owner);

        assertEq(vm.load(d, EIP1967_IMPLEMENTATION_SLOT), stub, "slot changed");
        IDiamondLoupe loupe = IDiamondLoupe(d);
        address registry = loupe.facetAddress(MinerRegistryFacet.registerMiner.selector);
        assertEq(loupe.facetAddress(rq[0]), registry, "requalifyMiner not on MinerRegistryFacet");
        address imp = loupe.facetAddress(AdminImportFacet.importWasms.selector);
        assertTrue(imp != address(0) && imp != oldImport, "AdminImportFacet not replaced");
        bytes4[] memory a = FacetSelectors.getAdminImportSelectors();
        for (uint256 i = 0; i < a.length; i++) {
            assertEq(loupe.facetAddress(a[i]), imp);
        }
        assertTrue(AdminImportFacet(d).adminImportOpen());
        // Every route moved off its old facet, none dropped; planning again adds nothing.
        for (uint256 i = 0; i < before.length; i++) {
            for (uint256 j = 0; j < before[i].functionSelectors.length; j++) {
                address f = loupe.facetAddress(before[i].functionSelectors[j]);
                assertTrue(f != address(0) && f != before[i].facetAddress, "a route was dropped or not moved");
            }
        }
        (, IDiamondCut.FacetCut[][] memory again) = h.plan(d, true);
        _index(again);
        for (uint256 g = 0; g < again.length; g++) {
            for (uint256 i = 0; i < again[g].length; i++) {
                assertEq(uint8(again[g][i].action), uint8(IDiamondCut.FacetCutAction.Replace));
            }
        }
        // The moved body runs through the diamond.
        vm.expectRevert(bytes("MinerRegistryFacet: not the owner"));
        MinerRegistryFacet(d).requalifyMiner(1, "CHAT_COMPLETION");
        vm.expectRevert(bytes("MinerRegistryFacet: not found"));
        MinerLifecycleFacet(d).offerMiner(1, address(2));
    }

    /// upgrade() marks the BLS keys already seated, so none backs a second seat.
    function test_upgradeBackfillsSeatedBlsKeys() public {
        address owner = makeAddr("owner");
        address d = h.fresh(owner);
        bytes memory key = new bytes(256);
        key[0] = 0x01;
        bytes4[] memory sel = new bytes4[](1);
        sel[0] = SeatSeeder.seed.selector;
        IDiamondCut.FacetCut[] memory c = new IDiamondCut.FacetCut[](1);
        c[0] = IDiamondCut.FacetCut(address(new SeatSeeder()), IDiamondCut.FacetCutAction.Add, sel);
        vm.startPrank(owner);
        IDiamondCut(d).diamondCut(c, address(0), "");
        SeatSeeder(d).seed(address(0xD1), key);
        c[0] = IDiamondCut.FacetCut(address(0), IDiamondCut.FacetCutAction.Remove, sel);
        IDiamondCut(d).diamondCut(c, address(0), "");
        vm.stopPrank();
        bytes32 used = keccak256(abi.encode(keccak256(key), keccak256("telegraph.validator.bls-key.v1")));
        assertEq(vm.load(d, used), bytes32(0));

        h.upgradeAs(d, owner);

        assertEq(uint256(vm.load(d, used)), 1, "seated key not marked");
    }

    /// The owner key pauses around the cuts, as the Safe files do; a paused diamond stays paused.
    function test_ownerUpgradePausesAroundTheCuts() public {
        address owner = makeAddr("owner");
        address d = h.fresh(owner);
        assertEq(_upgradeEvents(d, owner), "P1 C C C P0 ");
        assertFalse(SettlementFacet(d).paused());

        vm.prank(owner);
        SettlementFacet(d).pause();
        assertEq(_upgradeEvents(d, owner), "C C C ");
        assertTrue(SettlementFacet(d).paused());
    }

    /// A diamond from before the split is paused with setPaused(true); a new one with pause().
    function test_pauseCallMatchesTheDiamond() public {
        assertEq(h.pauseCall(address(_snapshot())), abi.encodeWithSignature("setPaused(bool)", true));
        assertEq(h.pauseCall(h.fresh(address(this))), abi.encodeCall(SettlementFacet.pause, ()));
    }

    /// The diamond's PausedSet (P1/P0) and DiamondCut (C) events during one owner upgrade, in order.
    function _upgradeEvents(address d, address owner) internal returns (string memory s) {
        vm.recordLogs();
        h.upgradeAs(d, owner);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter != d) continue;
            if (logs[i].topics[0] == keccak256("PausedSet(bool)")) {
                s = string.concat(s, abi.decode(logs[i].data, (bool)) ? "P1 " : "P0 ");
            } else if (logs[i].topics[0] == keccak256("DiamondCut((address,uint8,bytes4[])[],address,bytes)")) {
                s = string.concat(s, "C ");
            }
        }
    }

    /// Same checks on a Sepolia fork, when UPGRADE_PLAN_RPC is set: the
    /// snapshot is the live diamond at its block, and the real guards pass.
    function test_livePlanOnFork() public {
        string memory rpc = vm.envOr("UPGRADE_PLAN_RPC", string(""));
        vm.skip(bytes(rpc).length == 0);
        vm.createSelectFork(rpc, SNAPSHOT_BLOCK);
        for (uint256 i = 0; i < liveSels.length; i++) {
            assertEq(IDiamondLoupe(LIVE).facetAddress(liveSels[i]), liveFacets[i], "snapshot differs from the chain");
        }
        uint256 n;
        IDiamondLoupe.Facet[] memory fs = IDiamondLoupe(LIVE).facets();
        for (uint256 i = 0; i < fs.length; i++) {
            n += fs[i].functionSelectors.length;
        }
        assertEq(n, liveSels.length);
        h = new PlanHarness();
        h.refuseUnsafe(LIVE);
        (UpgradeDiamond.Want[] memory want, IDiamondCut.FacetCut[][] memory cuts) = h.plan(LIVE, false);
        _checkLivePlan(want, cuts);
    }

    function _checkLivePlan(UpgradeDiamond.Want[] memory want, IDiamondCut.FacetCut[][] memory cuts) internal {
        assertEq(cuts.length, 3);
        _index(cuts);
        // Every live selector is Replaced onto the facet that wants it, except the ones the script
        // declares as Removed (setPaused split; the V2 resolveJob(address[]) / resolveJobMessage
        // (address[]) swaps for the V3 uint256[] forms, #511).
        for (uint256 i = 0; i < liveSels.length; i++) {
            bytes4 s = liveSels[i];
            bool declaredRemoved;
            for (uint256 r = 0; r < h.removed().length && !declaredRemoved; r++) declaredRemoved = h.removed()[r] == s;
            if (declaredRemoved) {
                assertEq(act[s], uint256(IDiamondCut.FacetCutAction.Remove) + 1, vm.toString(abi.encodePacked(s)));
                continue;
            }
            assertEq(act[s], uint256(IDiamondCut.FacetCutAction.Replace) + 1, vm.toString(abi.encodePacked(s)));
            assertEq(to[s], _wantFacet(want, s));
        }
        // Each wanted selector goes to its facet; the ones not live are Added.
        for (uint256 w = 0; w < want.length; w++) {
            for (uint256 j = 0; j < want[w].sels.length; j++) {
                bytes4 s = want[w].sels[j];
                assertTrue(act[s] != 0, "wanted selector not in the plan");
                assertEq(to[s], want[w].facet);
                if (act[s] == uint256(IDiamondCut.FacetCutAction.Add) + 1) assertFalse(_isLive(s));
            }
        }
        // requalifyMiner leaves its own facet for MinerRegistryFacet, in the registry cut.
        bytes4 rq = MinerRegistryFacet.requalifyMiner.selector;
        assertEq(_liveFacet(rq), REQUALIFY_FACET);
        assertEq(to[rq], want[4].facet);
        assertEq(to[MinerRegistryFacet.registerMiner.selector], want[4].facet);
        assertEq(cutOf[rq], 1);
        // AdminImportFacet: a fresh copy, in the same cut as the libraries it links.
        bytes4[] memory a = FacetSelectors.getAdminImportSelectors();
        assertTrue(want[18].facet != address(0) && want[18].facet != ADMIN_IMPORT_FACET);
        for (uint256 i = 0; i < a.length; i++) {
            assertEq(_liveFacet(a[i]), ADMIN_IMPORT_FACET);
            assertEq(to[a[i]], want[18].facet);
            assertEq(cutOf[a[i]], 1);
        }
        // MinerLifecycleFacet's 5 are new: Added beside MinerRegistryFacet, in the registry cut.
        bytes4[] memory ml = FacetSelectors.getMinerLifecycleSelectors();
        for (uint256 i = 0; i < ml.length; i++) {
            assertFalse(_isLive(ml[i]));
            assertEq(act[ml[i]], uint256(IDiamondCut.FacetCutAction.Add) + 1);
            assertEq(to[ml[i]], want[19].facet);
            assertEq(cutOf[ml[i]], 1);
        }
        // EscrowBondFacet's 5 move to the new one.
        bytes4[] memory e = FacetSelectors.getEscrowBondSelectors();
        for (uint256 i = 0; i < e.length; i++) {
            assertTrue(_isLive(e[i]));
            assertEq(to[e[i]], want[17].facet);
        }
    }

    /// Fills act/to/cutOf; a selector in two entries fails.
    function _index(IDiamondCut.FacetCut[][] memory cuts) internal {
        for (uint256 g = 0; g < cuts.length; g++) {
            for (uint256 i = 0; i < cuts[g].length; i++) {
                IDiamondCut.FacetCut memory c = cuts[g][i];
                if (c.action == IDiamondCut.FacetCutAction.Remove) {
                    // Every selector a Remove drops must be one the script itself declares (#269/#278
                    // history, the setPaused split, the V3 resolveJob swaps) — never anything else.
                    for (uint256 j = 0; j < c.functionSelectors.length; j++) {
                        bool declared;
                        for (uint256 r = 0; r < h.removed().length && !declared; r++) declared = h.removed()[r] == c.functionSelectors[j];
                        assertTrue(declared, "a Remove the script does not declare");
                    }
                }
                for (uint256 j = 0; j < c.functionSelectors.length; j++) {
                    bytes4 s = c.functionSelectors[j];
                    assertEq(act[s], 0, "selector planned twice");
                    act[s] = uint256(c.action) + 1;
                    to[s] = c.facetAddress;
                    cutOf[s] = g;
                }
            }
        }
    }

    function _wantFacet(UpgradeDiamond.Want[] memory want, bytes4 s) internal pure returns (address f) {
        for (uint256 w = 0; w < want.length; w++) {
            for (uint256 j = 0; j < want[w].sels.length; j++) {
                if (want[w].sels[j] == s) {
                    require(f == address(0), "wanted twice");
                    f = want[w].facet;
                }
            }
        }
    }

    function _isLive(bytes4 s) internal view returns (bool) {
        return _liveFacet(s) != address(0);
    }

    function _liveFacet(bytes4 s) internal view returns (address) {
        for (uint256 i = 0; i < liveSels.length; i++) {
            if (liveSels[i] == s) return liveFacets[i];
        }
        return address(0);
    }
}
