// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "../evm/facets/IntentRegistryFacet.sol";
import "../evm/facets/MinerRegistryFacet.sol";
import "../script/FacetSelectors.sol";
import "../evm/facets/AdminFacet.sol";
import "../evm/facets/core/Diamond.sol";
import "../evm/interfaces/diamond/IDiamondCut.sol";
import "../evm/libraries/LibIntentCatalog.sol";

/// Collector approvals, updateMinerFor and the migration import
/// (LibRegistrationAuth, LibMigrationOps): who may register what for whom,
/// and that nobody else can. Intents are no longer added by approval: they
/// are proposed and approved on chain (MinerRegistryFacet.t.sol).
contract RegistrationAuthTest is Test {
    address internal diamond;
    MinerRegistryFacet internal miners;
    IntentRegistryFacet internal entities;

    address internal admin = address(0xADAD);
    uint256 internal approverKey = 0xA11CE;
    address internal approver;
    uint256 internal ownerKey = 0xB0B;
    address internal owner;
    address internal registrant = address(0xCAFE);
    address internal stranger = address(0xBAD);
    address internal fee = address(0xFEE);

    string internal constant INTENT = "WEATHER_FORECAST";

    function setUp() public {
        approver = vm.addr(approverKey);
        owner = vm.addr(ownerKey);

        MinerRegistryFacet mr = new MinerRegistryFacet();
        IntentRegistryFacet ir = new IntentRegistryFacet();
        AdminFacet af = new AdminFacet();

        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](4);
        bytes4[] memory a = new bytes4[](5);
        a[0] = AdminFacet.initializeDiamond.selector;
        a[1] = AdminFacet.owner.selector;
        a[2] = AdminFacet.diamondCut.selector;
        a[3] = AdminFacet.transferOwnership.selector;
        a[4] = AdminFacet.acceptOwnership.selector;
        cuts[0] = IDiamondCut.FacetCut(address(af), IDiamondCut.FacetCutAction.Add, a);

        bytes4[] memory m = new bytes4[](15);
        m[0] = MinerRegistryFacet.registerMiner.selector;
        m[1] = MinerRegistryFacet.deregisterMiner.selector;
        m[2] = MinerRegistryFacet.updateMiner.selector;
        m[3] = MinerRegistryFacet.updateMinerFor.selector;
        m[4] = MinerRegistryFacet.getMiner.selector;
        m[5] = MinerRegistryFacet.minerCount.selector;
        m[6] = MinerRegistryFacet.isCanonicalIntent.selector;
        m[7] = MinerRegistryFacet.addPrefixes.selector;
        m[8] = MinerRegistryFacet.setRegistrationApprover.selector;
        m[9] = MinerRegistryFacet.registrationApprover.selector;
        m[10] = MinerRegistryFacet.importMiners.selector;
        m[11] = MinerRegistryFacet.closeMigration.selector;
        m[12] = MinerRegistryFacet.migrationOpen.selector;
        m[13] = MinerRegistryFacet.minerBond.selector;
        m[14] = MinerRegistryFacet.removeIntent.selector;
        cuts[1] = IDiamondCut.FacetCut(address(mr), IDiamondCut.FacetCutAction.Add, m);

        bytes4[] memory e = new bytes4[](5);
        e[0] = IntentRegistryFacet.registerCollectorApproved.selector;
        e[1] = IntentRegistryFacet.getCollector.selector;
        e[2] = IntentRegistryFacet.deregisterEntity.selector;
        e[3] = IntentRegistryFacet.metaTxNonce.selector;
        e[4] = IntentRegistryFacet.registerCollector.selector;
        cuts[2] = IDiamondCut.FacetCut(address(ir), IDiamondCut.FacetCutAction.Add, e);

        cuts[3] = IDiamondCut.FacetCut(address(new IntentCatalogFacet()), IDiamondCut.FacetCutAction.Add, FacetSelectors.getIntentCatalogSelectors());
        diamond = address(new Diamond(cuts, Diamond.DiamondArgs({owner: admin})));
        AdminFacet(diamond).initializeDiamond("ETH", 1, "Telegraph", "MSG", address(0), 0);
        miners = MinerRegistryFacet(diamond);
        entities = IntentRegistryFacet(diamond);

        // The prefix WEATHER (judgment) and one intent under it.
        string[] memory prefixes = new string[](1);
        uint8[] memory kinds = new uint8[](1);
        (prefixes[0], kinds[0]) = ("WEATHER", 3);
        LibIntentCatalog.Spec memory none;
        vm.startPrank(admin);
        miners.addPrefixes(prefixes, kinds);
        IntentCatalogFacet(address(miners)).addIntent(INTENT, "weather forecasts", none);
        vm.stopPrank();
        _setApprover(approver);
    }

    // ── helpers ──────────────────────────────────────────────────────────────

    function _setApprover(address a) internal {
        vm.startPrank(admin);
        miners.setRegistrationApprover(a);
        vm.stopPrank();
    }

    function _sign(uint256 key, bytes32 structHash) internal view returns (bytes memory) {
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("Telegraph"),
                keccak256("1"),
                block.chainid,
                diamond
            )
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, keccak256(abi.encodePacked("\x19\x01", domain, structHash)));
        return abi.encodePacked(r, s, v);
    }

    function _collectorApproval(address forWhom, string memory url, bytes32 h, address feeAddr, uint256 deadline)
        internal
        view
        returns (bytes memory)
    {
        return _collectorApprovalBy(approverKey, forWhom, url, h, feeAddr, deadline);
    }

    function _collectorApprovalBy(
        uint256 key,
        address forWhom,
        string memory url,
        bytes32 h,
        address feeAddr,
        uint256 deadline
    ) internal view returns (bytes memory) {
        return _sign(
            key,
            keccak256(
                abi.encode(
                    keccak256(
                        "ApproveCollector(address registrant,string yamlUrl,bytes32 yamlHash,address feeAddress,uint256 deadline)"
                    ),
                    forWhom,
                    keccak256(bytes(url)),
                    h,
                    feeAddr,
                    deadline
                )
            )
        );
    }

    function _intents() internal pure returns (string[] memory list) {
        list = new string[](1);
        list[0] = INTENT;
    }

    function _minerImport(uint256 id, address who, bytes32 h)
        internal
        pure
        returns (LibMigrationOps.MinerImport memory)
    {
        return LibMigrationOps.MinerImport({
            registrationId: id,
            miner: who,
            yamlUrl: "https://example.com/m.yaml",
            yamlHash: h,
            feeAddress: address(0xFEE),
            minPriceUsdc: 10_000,
            supportedIntents: _intents()
        });
    }

    // ── pipeline approvals ───────────────────────────────────────────────────

    function test_approvalExpires() public {
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 h = keccak256("collector yaml");
        bytes memory approval = _collectorApproval(registrant, "https://example.com/c.yaml", h, fee, deadline);
        vm.warp(deadline + 1);
        vm.prank(registrant);
        vm.expectRevert("approval expired");
        entities.registerCollectorApproved("https://example.com/c.yaml", h, fee, deadline, approval);
    }

    function test_onlyTheCurrentApproverCounts() public {
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 h = keccak256("collector yaml");
        string memory url = "https://example.com/c.yaml";
        bytes memory byStranger = _collectorApprovalBy(0x5713, registrant, url, h, fee, deadline);
        vm.prank(registrant);
        vm.expectRevert("not approved");
        entities.registerCollectorApproved(url, h, fee, deadline, byStranger);

        // Rotating the approver voids what the old one signed; zero turns approvals off.
        bytes memory old = _collectorApproval(registrant, url, h, fee, deadline);
        _setApprover(address(0x7777));
        vm.prank(registrant);
        vm.expectRevert("not approved");
        entities.registerCollectorApproved(url, h, fee, deadline, old);
        _setApprover(address(0));
        vm.prank(registrant);
        vm.expectRevert("approvals off");
        entities.registerCollectorApproved(url, h, fee, deadline, old);
    }

    function test_onlyTheAdminSetsTheApprover() public {
        vm.prank(stranger);
        vm.expectRevert("not the owner");
        miners.setRegistrationApprover(stranger);
        assertEq(miners.registrationApprover(), approver);
    }

    function test_approvedCollectorBelongsToItsRegistrant() public {
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 h = keccak256("collector yaml");
        bytes memory approval = _collectorApproval(registrant, "https://example.com/c.yaml", h, fee, deadline);
        vm.prank(registrant);
        uint256 id = entities.registerCollectorApproved("https://example.com/c.yaml", h, fee, deadline, approval);
        (address collector,,,,, bool active, address approvedBy) = entities.getCollector(id);
        assertEq(collector, registrant);
        assertEq(approvedBy, approver);
        assertTrue(active);

        // Nobody else may end it; its registrant may, and so may an admin.
        vm.prank(stranger);
        vm.expectRevert("IntentRegistryFacet: not admin");
        entities.deregisterEntity(id, 1);
        vm.prank(registrant);
        entities.deregisterEntity(id, 1);
    }

    /// The owner registers a collector as itself; once ownership has moved it
    /// can no longer end it. The owner can still end any collector.
    function test_aReplacedOwnerCannotEndItsCollectors() public {
        vm.prank(admin);
        uint256 id = entities.registerCollector("https://example.com/a.yaml", keccak256("admin yaml"), fee);
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 h = keccak256("collector yaml");
        bytes memory approval = _collectorApproval(registrant, "https://example.com/c.yaml", h, fee, deadline);
        vm.prank(registrant);
        uint256 approved = entities.registerCollectorApproved("https://example.com/c.yaml", h, fee, deadline, approval);
        vm.prank(admin);
        entities.deregisterEntity(approved, 1);

        address next = address(0xAD2);
        vm.prank(admin);
        AdminFacet(diamond).transferOwnership(next);
        vm.prank(next);
        AdminFacet(diamond).acceptOwnership();

        vm.prank(admin);
        vm.expectRevert("IntentRegistryFacet: not admin");
        entities.deregisterEntity(id, 1);
        vm.prank(next);
        entities.deregisterEntity(id, 1);
    }

    function test_collectorApprovalCannotBeTakenOver() public {
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 h = keccak256("collector yaml");
        bytes memory approval = _collectorApproval(registrant, "https://example.com/c.yaml", h, fee, deadline);
        vm.prank(stranger);
        vm.expectRevert("not approved");
        entities.registerCollectorApproved("https://example.com/c.yaml", h, fee, deadline, approval);
        // Nor its payout redirected.
        vm.prank(registrant);
        vm.expectRevert("not approved");
        entities.registerCollectorApproved("https://example.com/c.yaml", h, stranger, deadline, approval);
    }

    // ── updateMinerFor ───────────────────────────────────────────────────────

    function _updateSig(uint256 key, address miner, uint256 oldId, string memory url, uint256 nonce, uint256 deadline)
        internal
        view
        returns (bytes memory)
    {
        bytes32[] memory ih = new bytes32[](1);
        ih[0] = keccak256(bytes(INTENT));
        return _sign(
            key,
            keccak256(
                abi.encode(
                    keccak256(
                        "UpdateMiner(address miner,uint256 oldRegistrationId,string yamlUrl,bytes32 yamlHash,address feeAddress,uint256 minPriceUsdc,string[] supportedIntents,uint256 maxBond,uint256 nonce,uint256 deadline)"
                    ),
                    miner,
                    oldId,
                    keccak256(bytes(url)),
                    keccak256("v2"),
                    fee,
                    uint256(10_000),
                    keccak256(abi.encodePacked(ih)),
                    type(uint256).max,
                    nonce,
                    deadline
                )
            )
        );
    }

    /// Miner registration waits for the migration to close (audit D-R01).
    function _closeMigration() internal {
        vm.prank(admin);
        miners.closeMigration();
    }

    function test_updateMinerForActsAsTheSigner() public {
        _closeMigration();
        vm.prank(owner);
        uint256 oldId = miners.registerMiner("https://example.com/v1.yaml", keccak256("v1"), fee, 10_000, _intents());
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _updateSig(ownerKey, owner, oldId, "https://example.com/v2.yaml", 1, deadline); // nonce 1: the direct registerMiner bumped it

        vm.prank(stranger); // a relayer pays the gas
        uint256 newId = miners.updateMinerFor(
            owner, oldId, "https://example.com/v2.yaml", keccak256("v2"), fee, 10_000, _intents(), type(uint256).max, deadline, sig
        );
        assertEq(newId, oldId, "the id stays");
        (address m, string memory url,, bool active,,,,) = miners.getMiner(newId);
        assertEq(m, owner);
        assertEq(url, "https://example.com/v2.yaml");
        assertTrue(active);
        assertEq(entities.metaTxNonce(owner), 2);

        // The same signature cannot be relayed twice.
        vm.expectRevert("LibMetaTx: bad signature");
        miners.updateMinerFor(
            owner, newId, "https://example.com/v2.yaml", keccak256("v2"), fee, 10_000, _intents(), type(uint256).max, deadline, sig
        );
    }

    function test_updateMinerForRejectsATamperedOrForeignCall() public {
        _closeMigration();
        vm.prank(owner);
        uint256 oldId = miners.registerMiner("https://example.com/v1.yaml", keccak256("v1"), fee, 10_000, _intents());
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _updateSig(ownerKey, owner, oldId, "https://example.com/v2.yaml", 1, deadline);
        vm.expectRevert("LibMetaTx: bad signature");
        miners.updateMinerFor(
            owner, oldId, "https://evil.example/v2.yaml", keccak256("v2"), fee, 10_000, _intents(), type(uint256).max, deadline, sig
        );

        // A signer cannot update a registration that is not theirs.
        uint256 strangerKey = 0x5713;
        address s = vm.addr(strangerKey);
        bytes memory theirs = _updateSig(strangerKey, s, oldId, "https://example.com/v2.yaml", 0, deadline);
        vm.expectRevert("MinerRegistryFacet: not the registrant");
        miners.updateMinerFor(
            s, oldId, "https://example.com/v2.yaml", keccak256("v2"), fee, 10_000, _intents(), type(uint256).max, deadline, theirs
        );
    }

    // ── migration import ─────────────────────────────────────────────────────

    function test_importKeepsOwnersAndIds() public {
        LibMigrationOps.MinerImport[] memory batch = new LibMigrationOps.MinerImport[](2);
        batch[0] = _minerImport(5, owner, keccak256("a"));
        batch[1] = _minerImport(9, registrant, keccak256("b"));
        vm.prank(admin);
        miners.importMiners(batch);

        (address m5,,, bool a5,,,,) = miners.getMiner(5);
        (address m9,,, bool a9,,,,) = miners.getMiner(9);
        assertEq(m5, owner);
        assertEq(m9, registrant);
        assertTrue(a5 && a9);
        assertEq(miners.minerCount(), 9);

        // The owner controls the copy like any registration of its own.
        vm.prank(owner);
        miners.deregisterMiner(5);
        vm.prank(stranger);
        vm.expectRevert("MinerRegistryFacet: not the registrant");
        miners.deregisterMiner(9);

        // Registration opens once the import is done, and continues after
        // the highest imported id.
        vm.prank(stranger);
        vm.expectRevert("registration opens when the migration closes");
        miners.registerMiner("https://example.com/s.yaml", keccak256("s"), fee, 10_000, _intents());
        _closeMigration();
        vm.prank(stranger);
        assertEq(miners.registerMiner("https://example.com/s.yaml", keccak256("s"), fee, 10_000, _intents()), 10);
    }

    function test_importIsAdminOnlyAndIdsMustAscend() public {
        LibMigrationOps.MinerImport[] memory one = new LibMigrationOps.MinerImport[](1);
        one[0] = _minerImport(5, owner, keccak256("a"));
        vm.prank(stranger);
        vm.expectRevert("not the owner");
        miners.importMiners(one);

        vm.startPrank(admin);
        miners.importMiners(one);
        vm.expectRevert("MinerRegistryFacet: id taken");
        miners.importMiners(one);
        one[0] = _minerImport(3, owner, keccak256("c"));
        vm.expectRevert("MinerRegistryFacet: id taken");
        miners.importMiners(one);
        // A copy still passes the registration checks.
        one[0] = _minerImport(7, owner, keccak256("d"));
        one[0].supportedIntents[0] = "NOT_CANONICAL";
        vm.expectRevert("MinerRegistryFacet: unsupported intent");
        miners.importMiners(one);
        vm.stopPrank();
    }

    function test_closeMigrationIsForGood() public {
        assertTrue(miners.migrationOpen());
        vm.prank(stranger);
        vm.expectRevert("not the owner");
        miners.closeMigration();

        vm.startPrank(admin);
        miners.closeMigration();
        assertFalse(miners.migrationOpen());
        LibMigrationOps.MinerImport[] memory one = new LibMigrationOps.MinerImport[](1);
        one[0] = _minerImport(5, owner, keccak256("a"));
        vm.expectRevert("migration closed");
        miners.importMiners(one);
        vm.expectRevert("migration closed");
        miners.closeMigration();
        vm.stopPrank();
    }
}
