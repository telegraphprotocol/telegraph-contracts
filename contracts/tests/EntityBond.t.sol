// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";
import "../evm/libraries/DiamondStorage.sol";
import "../evm/libraries/LibIntentCatalog.sol";

/// Writes a WASM record's bondAmount the way the old 10,000 USDC WASM_BOND
/// left it (before 2026-08-05): USDC LibMinerBond.total never counted.
contract LegacyWasmBondSetter {
    function __setLegacyWasmBond(uint256 id, uint256 amount) external {
        DiamondStorage.getStorage().wasmRecords[id].bondAmount = amount;
    }
}

/// The other fixed-value bonds (Ahmed, 2026-10-14): a WASM adapter $5, a
/// material contributor $1 and an intent proposal, USD-fixed and paid in
/// USDC, given back in full after the release delay.
contract EntityBondTest is FlywheelFixture {
    address internal author = address(0xA07);
    address internal contributor = address(0xC07);
    address internal proposer = address(0xB07);

    /// A judgment intent under this suite's own prefix: proposed with no spec. (Not WEATHER_CHECK: the
    /// shared fixture seeds that name as an intent, and a name cannot be both a prefix and an intent.)
    string internal constant PROPOSED = "BOND_TEST_LAHORE";

    function setUp() public override {
        super.setUp();
        _cutMinerRegistry(); // withdrawMinerBond, minerBondParams
        _cutIntentRegistry();
        // A scoring module is registered on a prefix (LibIntentCatalog).
        MinerRegistryFacet(diamond).addPrefix("BOND_TEST", 3);
    }

    function _ready(uint32 delay) internal {
        MinerRegistryFacet(diamond).setMinerBondParams(
            LibMinerBond.Params({baseUsd: 1_000_000, additionalUsd: 100_000, bulkUsd: 70_000, fullPriceIntents: 9, releaseDelay: delay})
        );
        IntentRegistryFacet(diamond).setEntityBonds(5_000_000, 1_000_000);
    }

    function _fund(address who) internal {
        usdc.mint(who, 100e6);
        vm.prank(who);
        usdc.approve(diamond, type(uint256).max);
    }

    function _bondOf(uint256 wasmId) internal view returns (uint256 bond) {
        (,,,,,, bond,,) = IntentRegistryFacet(diamond).getWasm(wasmId);
    }

    /// Audit #17: a relayed adapter registration takes at most the signed maxBond.
    function test_adapterBond_relayedRegistrationStaysWithinSignedMaxBond() public {
        _ready(1 days);
        bytes4[] memory sel = new bytes4[](1);
        sel[0] = IntentRegistryFacet.registerWasmFor.selector;
        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](1);
        cuts[0] = IDiamondCut.FacetCut(address(new IntentRegistryFacet()), IDiamondCut.FacetCutAction.Add, sel);
        IDiamondCut(diamond).diamondCut(cuts, address(0), "");

        uint256 key = 0xA0A1;
        address signer = vm.addr(key);
        _fund(signer);
        (,, uint256 m,) = IntentRegistryFacet(diamond).entityBonds();
        uint256 deadline = block.timestamp + 1 hours;

        bytes memory low = _registerWasmSig(key, signer, m - 1, deadline);
        vm.expectRevert("bond above maxBond");
        IntentRegistryFacet(diamond).registerWasmFor(
            signer, keccak256("wasm"), "ipfs://w", "BOND_TEST", signer, "https://run.example/w", m - 1, deadline, low
        );

        bytes memory ok = _registerWasmSig(key, signer, m, deadline);
        uint256 id = IntentRegistryFacet(diamond).registerWasmFor(
            signer, keccak256("wasm"), "ipfs://w", "BOND_TEST", signer, "https://run.example/w", m, deadline, ok
        );
        assertEq(_bondOf(id), m);
    }

    function _registerWasmSig(uint256 key, address who, uint256 maxBond, uint256 deadline)
        internal
        view
        returns (bytes memory)
    {
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(
                    "RegisterWasm(address author,bytes32 wasmHash,string wasmUrl,string intent,address feeAddress,string wasmRunnableUrl,uint256 maxBond,uint256 nonce,uint256 deadline)"
                ),
                who,
                keccak256("wasm"),
                keccak256(bytes("ipfs://w")),
                keccak256(bytes("BOND_TEST")),
                who,
                keccak256(bytes("https://run.example/w")),
                maxBond,
                uint256(0),
                deadline
            )
        );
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

    function test_adapterBond_postedOnRegistrationAndGivenBackInFull() public {
        _ready(1 days);
        _fund(author);
        (,, uint256 m,) = IntentRegistryFacet(diamond).entityBonds();
        assertEq(m, 5e6, "$5");
        uint256 owed0 = TreasuryFacet(diamond).obligations(address(usdc));
        vm.prank(author);
        uint256 id = IntentRegistryFacet(diamond).registerWasm(keccak256("wasm"), "ipfs://w", "BOND_TEST", author, "https://run.example/w");
        assertEq(_bondOf(id), m, "the record holds the USDC posted");
        assertEq(usdc.balanceOf(author), 100e6 - m);
        uint256 rescuable = TreasuryFacet(diamond).rescuableBalance(address(usdc));
        assertEq(TreasuryFacet(diamond).obligations(address(usdc)), owed0 + m, "the bond is owed (audit.sh)");

        vm.prank(author);
        IntentRegistryFacet(diamond).deregisterEntity(id, 2);
        assertEq(_bondOf(id), 0);
        vm.prank(author);
        vm.expectRevert(bytes("bond still locked"));
        MinerRegistryFacet(diamond).withdrawMinerBond();
        vm.warp(vm.getBlockTimestamp() + 1 days);
        vm.prank(author);
        MinerRegistryFacet(diamond).withdrawMinerBond();
        assertEq(usdc.balanceOf(author), 100e6, "every wei back");
        assertEq(TreasuryFacet(diamond).rescuableBalance(address(usdc)), rescuable, "never rescuable");
    }

    /// D-R02: deregistering a WASM with a pre-August bond releases nothing.
    /// That USDC was never counted, so releasing it paid the author out of
    /// other bonds' USDC (or underflowed total).
    function test_adapterBond_legacyBondIsNotReleased() public {
        bytes4[] memory sel = new bytes4[](1);
        sel[0] = LegacyWasmBondSetter.__setLegacyWasmBond.selector;
        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](1);
        cuts[0] = IDiamondCut.FacetCut(address(new LegacyWasmBondSetter()), IDiamondCut.FacetCutAction.Add, sel);
        IDiamondCut(diamond).diamondCut(cuts, address(0), "");

        vm.prank(author); // bonds off: nothing posted, nothing counted
        uint256 id = IntentRegistryFacet(diamond).registerWasm(keccak256("wasm"), "ipfs://w", "BOND_TEST", author, "https://run.example/w");
        LegacyWasmBondSetter(diamond).__setLegacyWasmBond(id, 10_000e6);

        vm.prank(author);
        IntentRegistryFacet(diamond).deregisterEntity(id, 2);
        (uint256 released,) = MinerRegistryFacet(diamond).releasedMinerBond(author);
        assertEq(released, 0, "nothing released");
        assertEq(_bondOf(id), 10_000e6, "the old bond stays where it was, locked");
    }

    function test_adapterBond_noMachinaNoRegistration() public {
        _ready(0);
        vm.prank(author);
        vm.expectRevert();
        IntentRegistryFacet(diamond).registerWasm(keccak256("wasm"), "ipfs://w", "BOND_TEST", author, "https://run.example/w");
    }

    function test_adapterBond_offRegistersFree() public {
        vm.prank(author);
        uint256 id = IntentRegistryFacet(diamond).registerWasm(keccak256("wasm"), "ipfs://w", "BOND_TEST", author, "https://run.example/w");
        assertEq(_bondOf(id), 0);
    }

    function test_contributorBond_bondOnceUnbondWithdraw() public {
        _ready(0);
        _fund(contributor);
        vm.prank(contributor);
        uint256 m = IntentRegistryFacet(diamond).bondContributor();
        assertEq(m, 1e6, "$1");
        assertEq(IntentRegistryFacet(diamond).contributorBond(contributor), m);
        vm.prank(contributor);
        vm.expectRevert(bytes("already bonded"));
        IntentRegistryFacet(diamond).bondContributor();

        vm.prank(contributor);
        IntentRegistryFacet(diamond).unbondContributor();
        assertEq(IntentRegistryFacet(diamond).contributorBond(contributor), 0);
        vm.prank(contributor);
        MinerRegistryFacet(diamond).withdrawMinerBond();
        assertEq(usdc.balanceOf(contributor), 100e6);
    }

    function test_contributorBond_offCannotBond() public {
        vm.prank(contributor);
        vm.expectRevert(bytes("no contributor bond set"));
        IntentRegistryFacet(diamond).bondContributor();
    }

    function test_entityBonds_onlyAnOwnerSetsThem() public {
        vm.prank(author);
        vm.expectRevert();
        IntentRegistryFacet(diamond).setEntityBonds(1, 1);
    }

    // ── intent proposal bond (LibIntentCatalog) ─────────────────────────

    /// A $1 proposal bond, kept on rejection or not, with the price ready and
    /// the proposer funded. Returns the USDC it posted.
    function _propose(bool keepOnReject) internal returns (uint256 bond) {
        _ready(0);
        IntentCatalogFacet(diamond).setIntentProposalParams(1_000_000, keepOnReject);
        _fund(proposer);
        LibIntentCatalog.Spec memory none;
        vm.prank(proposer);
        IntentCatalogFacet(diamond).proposeIntent(PROPOSED, "Weather in Lahore.", none);
        bond = IntentCatalogFacet(diamond).getIntentProposal(PROPOSED).bond;
        assertEq(bond, 1e6, "$1");
        assertEq(usdc.balanceOf(proposer), 100e6 - bond);
    }

    function _withdrawAll(address who) internal {
        vm.prank(who);
        MinerRegistryFacet(diamond).withdrawMinerBond();
    }

    function test_proposalBond_returnedOnApproval() public {
        _propose(true); // keeping on rejection does not touch an approval
        uint256 rescuable = TreasuryFacet(diamond).rescuableBalance(address(usdc));
        LibIntentCatalog.Spec memory none;
        IntentCatalogFacet(diamond).approveIntent(PROPOSED, "Weather in Lahore.", none);
        _withdrawAll(proposer);
        assertEq(usdc.balanceOf(proposer), 100e6, "every wei back");
        assertEq(TreasuryFacet(diamond).rescuableBalance(address(usdc)), rescuable, "never rescuable");
    }

    function test_proposalBond_returnedOnRejectionByDefault() public {
        _propose(false);
        IntentCatalogFacet(diamond).rejectIntent(PROPOSED);
        _withdrawAll(proposer);
        assertEq(usdc.balanceOf(proposer), 100e6, "every wei back");
    }

    function test_proposalBond_returnedOnWithdrawal() public {
        _propose(true);
        vm.prank(proposer);
        IntentCatalogFacet(diamond).withdrawProposal(PROPOSED);
        _withdrawAll(proposer);
        assertEq(usdc.balanceOf(proposer), 100e6, "a withdrawal is never kept");
    }

    /// Kept: it is accrued to protocolFeesOwed, so the treasury takes it via
    /// claimProtocolFees (rescueERC20 refuses the settlement token — report
    /// 2026-12-23 F-03: unaccrued, the bond leaked into unobligated free USDC),
    /// and nothing is released to the proposer.
    function test_proposalBond_keptOnRejectionWhenSet() public {
        uint256 bond = _propose(true);
        uint256 owed = TreasuryFacet(diamond).protocolFeesOwed();
        IntentCatalogFacet(diamond).rejectIntent(PROPOSED);
        (uint256 released,) = MinerRegistryFacet(diamond).releasedMinerBond(proposer);
        assertEq(released, 0, "nothing released");
        assertEq(TreasuryFacet(diamond).protocolFeesOwed(), owed + bond, "the treasury's now");
    }

    /// Editing a pending proposal takes no further bond.
    function test_proposalBond_editTakesNoMore() public {
        uint256 bond = _propose(false);
        LibIntentCatalog.Spec memory none;
        vm.prank(proposer);
        IntentCatalogFacet(diamond).proposeIntent(PROPOSED, "Weather in Lahore, edited.", none);
        assertEq(IntentCatalogFacet(diamond).getIntentProposal(PROPOSED).bond, bond);
        assertEq(usdc.balanceOf(proposer), 100e6 - bond);
    }

    // ── registerIntent: no approval, its own bond (MN-001) ──────────────

    string internal constant REGISTERED = "BOND_TEST_PARIS";
    /// Field position of specOwner in LibIntentCatalog.Layout (proposalUsd and keepBondOnReject
    /// share a slot, intentKinds and registerIntentUsd take one each), for vm.store.
    uint256 internal constant _SPEC_OWNER_FIELD = 9;

    /// A $1 registration bond (its own setting, not proposalUsd), proposer
    /// funded. Returns nothing; the tests read the bond back.
    function _registerReady() internal {
        _ready(0);
        IntentCatalogFacet(diamond).setRegisterIntentUsd(1_000_000);
        _fund(proposer);
    }

    /// The fixture does not cut isCanonicalIntent; a registered intent has a creator.
    function _isLive(string memory name) internal view returns (bool) {
        (address creator,) = IntentCatalogFacet(diamond).getIntentCreator(name);
        return creator != address(0);
    }

    function test_registerIntent_anyoneRegistersWithoutApproval() public {
        _registerReady();
        LibIntentCatalog.Spec memory none;
        bytes32 id = keccak256(bytes(REGISTERED));
        vm.expectEmit(true, true, false, false);
        emit IntentCatalogFacet.IntentCreated(id, REGISTERED, proposer, 0);
        vm.prank(proposer);
        assertEq(IntentCatalogFacet(diamond).registerIntent(REGISTERED, "Weather in Paris.", none), id);

        assertTrue(_isLive(REGISTERED), "live, no approval step");
        (address creator, uint256 bond) = IntentCatalogFacet(diamond).getIntentCreator(REGISTERED);
        assertEq(creator, proposer);
        assertEq(bond, 1e6, "$1");
        assertEq(usdc.balanceOf(proposer), 100e6 - bond);
    }

    function test_registerIntent_neverEditsAnExistingIntent() public {
        _registerReady();
        LibIntentCatalog.Spec memory none;
        vm.prank(proposer);
        IntentCatalogFacet(diamond).registerIntent(REGISTERED, "First.", none);
        vm.prank(contributor);
        vm.expectRevert("IntentCatalog: intent exists");
        IntentCatalogFacet(diamond).registerIntent(REGISTERED, "Hijack.", none);
    }

    function test_registerIntent_refusedWhileAProposalIsPending() public {
        _registerReady();
        LibIntentCatalog.Spec memory none;
        vm.prank(contributor);
        IntentCatalogFacet(diamond).proposeIntent(REGISTERED, "Proposed first.", none);
        vm.prank(proposer);
        vm.expectRevert("IntentCatalog: proposal pending");
        IntentCatalogFacet(diamond).registerIntent(REGISTERED, "Registered.", none);
    }

    /// A new family is a new scoring module: prefixes stay admin-only.
    function test_registerIntent_needsARegisteredPrefix() public {
        _registerReady();
        LibIntentCatalog.Spec memory none;
        vm.prank(proposer);
        vm.expectRevert("IntentCatalog: no registered prefix");
        IntentCatalogFacet(diamond).registerIntent("NEW_FAMILY_X", "No prefix.", none);
        vm.prank(proposer);
        vm.expectRevert("not the owner");
        MinerRegistryFacet(diamond).addPrefix("NEW_FAMILY", 3);
    }

    function test_registerIntent_checksLikeAdd() public {
        _registerReady();
        LibIntentCatalog.Spec memory none;
        vm.prank(proposer);
        vm.expectRevert("MinerRegistryFacet: empty description");
        IntentCatalogFacet(diamond).registerIntent(REGISTERED, "", none);
    }

    function test_registerIntent_noFundsNoRegistration() public {
        _registerReady();
        LibIntentCatalog.Spec memory none;
        vm.prank(contributor); // never funded or approved
        vm.expectRevert();
        IntentCatalogFacet(diamond).registerIntent(REGISTERED, "Unfunded.", none);
        assertFalse(_isLive(REGISTERED));
    }

    /// With the setting at 0 (the default) there is no bond.
    function test_registerIntent_noBondByDefault() public {
        LibIntentCatalog.Spec memory none;
        vm.prank(proposer);
        IntentCatalogFacet(diamond).registerIntent(REGISTERED, "Free.", none);
        (address creator, uint256 bond) = IntentCatalogFacet(diamond).getIntentCreator(REGISTERED);
        assertEq(creator, proposer);
        assertEq(bond, 0);
    }

    function test_registerIntent_bondIsReleasedWhenTheIntentIsRemoved() public {
        _registerReady();
        LibIntentCatalog.Spec memory none;
        vm.prank(proposer);
        IntentCatalogFacet(diamond).registerIntent(REGISTERED, "Weather in Paris.", none);
        uint256 rescuable = TreasuryFacet(diamond).rescuableBalance(address(usdc));

        bytes4[] memory sel = new bytes4[](1);
        sel[0] = MinerRegistryFacet.removeIntent.selector;
        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](1);
        cuts[0] = IDiamondCut.FacetCut(address(new MinerRegistryFacet()), IDiamondCut.FacetCutAction.Add, sel);
        IDiamondCut(diamond).diamondCut(cuts, address(0), "");
        MinerRegistryFacet(diamond).removeIntent(REGISTERED);
        assertFalse(_isLive(REGISTERED));
        (address creator, uint256 bond) = IntentCatalogFacet(diamond).getIntentCreator(REGISTERED);
        assertEq(creator, address(0));
        assertEq(bond, 0);
        _withdrawAll(proposer);
        assertEq(usdc.balanceOf(proposer), 100e6, "every wei back");
        assertEq(TreasuryFacet(diamond).rescuableBalance(address(usdc)), rescuable, "never rescuable");
    }

    function test_registerIntent_ownSettingAdminOnly() public {
        vm.prank(proposer); // approved, but not by the caller
        vm.expectRevert("not the owner");
        IntentCatalogFacet(diamond).setRegisterIntentUsd(0);
        IntentCatalogFacet(diamond).setRegisterIntentUsd(2_000_000);
        assertEq(IntentCatalogFacet(diamond).registerIntentUsd(), 2_000_000);
        (uint64 proposalUsd,) = IntentCatalogFacet(diamond).intentProposalParams();
        assertEq(proposalUsd, 0, "apart from the proposal bond");
    }

    // ── the same question under a new name is refused; anything else is in ──

    function _weather(string memory city) internal pure returns (LibIntentCatalog.Spec memory sp) {
        string[] memory keys = new string[](1);
        keys[0] = city;
        sp = _weatherKeys(keys);
    }

    function _weatherKeys(string[] memory keys) internal pure returns (LibIntentCatalog.Spec memory sp) {
        sp.comparatorCode = 2;
        sp.toleranceBps = 50;
        sp.scale = 10_000;
        sp.questionKeys = keys;
        sp.questionTemplate = "What is the temperature in {key} right now?";
        sp.label = "weather";
        sp.responseFormat = '{"fields":[{"name":"temp","type":"number","scored":true}]}';
        sp.truthParams = "{}";
    }

    function _register(string memory name, LibIntentCatalog.Spec memory sp) internal {
        vm.prank(proposer);
        IntentCatalogFacet(diamond).registerIntent(name, "Weather.", sp);
    }

    function _cutRemoveIntent() internal {
        bytes4[] memory sel = new bytes4[](1);
        sel[0] = MinerRegistryFacet.removeIntent.selector;
        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](1);
        cuts[0] = IDiamondCut.FacetCut(address(new MinerRegistryFacet()), IDiamondCut.FacetCutAction.Add, sel);
        IDiamondCut(diamond).diamondCut(cuts, address(0), "");
    }

    function test_duplicate_sameQuestionUnderANewNameRefused() public {
        MinerRegistryFacet(diamond).addPrefix("DUP_TEST", 1);
        _register("DUP_TEST_DUBAI", _weather("Dubai"));
        vm.prank(contributor);
        vm.expectRevert("IntentCatalog: duplicate spec");
        IntentCatalogFacet(diamond).registerIntent("DUP_TEST_DXB", "Another name, same city.", _weather("Dubai"));
    }

    function test_duplicate_aDifferentCityIsAnotherIntent() public {
        MinerRegistryFacet(diamond).addPrefix("DUP_TEST", 1);
        _register("DUP_TEST_DUBAI", _weather("Dubai"));
        _register("DUP_TEST_LAHORE", _weather("Lahore"));
        assertTrue(_isLive("DUP_TEST_LAHORE"));
    }

    function test_duplicate_keyOrderDoesNotHideACopy_overlapIsAllowed() public {
        MinerRegistryFacet(diamond).addPrefix("DUP_TEST", 1);
        string[] memory ab = new string[](2);
        ab[0] = "Dubai";
        ab[1] = "Lahore";
        string[] memory ba = new string[](2);
        ba[0] = "Lahore";
        ba[1] = "Dubai";
        string[] memory ac = new string[](2);
        ac[0] = "Dubai";
        ac[1] = "Karachi";
        _register("DUP_TEST_AB", _weatherKeys(ab));
        vm.prank(proposer);
        vm.expectRevert("IntentCatalog: duplicate spec");
        IntentCatalogFacet(diamond).registerIntent("DUP_TEST_BA", "Same set.", _weatherKeys(ba));
        _register("DUP_TEST_AC", _weatherKeys(ac)); // overlapping, not equal: allowed
    }

    function test_duplicate_aDifferentTemplateOrFormatIsAnotherIntent() public {
        MinerRegistryFacet(diamond).addPrefix("DUP_TEST", 1);
        _register("DUP_TEST_TEMP", _weather("Dubai"));
        LibIntentCatalog.Spec memory rain = _weather("Dubai");
        rain.questionTemplate = "Will it rain in {key} today?";
        _register("DUP_TEST_RAIN", rain);
        LibIntentCatalog.Spec memory fmt = _weather("Dubai");
        fmt.responseFormat = '{"fields":[{"name":"temp_f","type":"number","scored":true}]}';
        _register("DUP_TEST_TEMPF", fmt);
    }

    function test_duplicate_judgmentGoesByItsDescription() public {
        LibIntentCatalog.Spec memory none;
        vm.prank(proposer);
        IntentCatalogFacet(diamond).registerIntent("BOND_TEST_ONE", "Weather in Lahore.", none);
        vm.prank(proposer);
        vm.expectRevert("IntentCatalog: duplicate spec");
        IntentCatalogFacet(diamond).registerIntent("BOND_TEST_TWO", "Weather in Lahore.", none);
        vm.prank(proposer);
        IntentCatalogFacet(diamond).registerIntent("BOND_TEST_THREE", "Weather in Dubai.", none);
    }

    function test_duplicate_removingTheIntentFreesTheQuestion() public {
        MinerRegistryFacet(diamond).addPrefix("DUP_TEST", 1);
        _cutRemoveIntent();
        _register("DUP_TEST_DUBAI", _weather("Dubai"));
        MinerRegistryFacet(diamond).removeIntent("DUP_TEST_DUBAI");
        _register("DUP_TEST_DXB", _weather("Dubai"));
        assertTrue(_isLive("DUP_TEST_DXB"));
    }

    function test_duplicate_theAdminIsNotRefusedAndTheFirstHolderStays() public {
        MinerRegistryFacet(diamond).addPrefix("DUP_TEST", 1);
        _register("DUP_TEST_DUBAI", _weather("Dubai"));
        IntentCatalogFacet(diamond).addIntent("DUP_TEST_DXB", "Admin copy.", _weather("Dubai"));
        bytes32 fp = IntentCatalogFacet(diamond).specFingerprint("DUP_TEST_X", "Weather.", _weather("Dubai"));
        assertEq(IntentCatalogFacet(diamond).intentWithSpec(fp), keccak256(bytes("DUP_TEST_DUBAI")));
    }

    function test_duplicate_caseAndSpacingDoNotHideACopy() public {
        MinerRegistryFacet(diamond).addPrefix("DUP_TEST", 1);
        _register("DUP_TEST_DUBAI", _weather("Dubai"));
        LibIntentCatalog.Spec memory sneaky = _weather("  DUBAI ");
        sneaky.questionTemplate = "What is  the TEMPERATURE in {key}\tright now? ";
        vm.prank(proposer);
        vm.expectRevert("IntentCatalog: duplicate spec");
        IntentCatalogFacet(diamond).registerIntent("DUP_TEST_DXB", "Sneaky.", sneaky);
        // Spaces inside a word are not collapsed away: Abu Dhabi is not AbuDhabi.
        _register("DUP_TEST_AD", _weather("Abu Dhabi"));
        _register("DUP_TEST_AD2", _weather("AbuDhabi"));
    }

    // ── retireIntent ────────────────────────────────────────────────────

    function test_retire_creatorTakesItBackWithinTheWindowAndGetsTheBond() public {
        _registerReady();
        LibIntentCatalog.Spec memory none;
        vm.prank(proposer);
        IntentCatalogFacet(diamond).registerIntent(REGISTERED, "Weather in Paris.", none);
        // Via LibIntentSpecOps then LibIntentRemoval: logged by the diamond, the creator as sender.
        vm.expectEmit(true, false, false, false, diamond);
        emit LibIntentRemoval.MinerBondReleased(proposer, 0, 0);
        vm.expectEmit(true, false, false, true, diamond);
        emit LibIntentRemoval.IntentRemoved(REGISTERED, proposer);
        vm.prank(proposer);
        IntentCatalogFacet(diamond).retireIntent(REGISTERED);
        assertFalse(_isLive(REGISTERED));
        _withdrawAll(proposer);
        assertEq(usdc.balanceOf(proposer), 100e6, "every wei back");
        // The name and the question are free again.
        vm.prank(proposer);
        IntentCatalogFacet(diamond).registerIntent(REGISTERED, "Weather in Paris.", none);
    }

    function test_retire_onlyTheCreator() public {
        _registerReady();
        LibIntentCatalog.Spec memory none;
        vm.prank(proposer);
        IntentCatalogFacet(diamond).registerIntent(REGISTERED, "Weather in Paris.", none);
        vm.prank(contributor);
        vm.expectRevert("IntentCatalog: not your intent");
        IntentCatalogFacet(diamond).retireIntent(REGISTERED);
        // Not even for an admin-added intent: nobody is its creator.
        IntentCatalogFacet(diamond).addIntent("BOND_TEST_ADMIN", "Admin added.", none);
        vm.prank(proposer);
        vm.expectRevert("IntentCatalog: not your intent");
        IntentCatalogFacet(diamond).retireIntent("BOND_TEST_ADMIN");
    }

    // ── versions: an edit is the next version, the old one stays readable ──

    function test_version_startsAtOneAndAnEditStartsTheNext() public {
        MinerRegistryFacet(diamond).addPrefix("DUP_TEST", 1);
        _register("DUP_TEST_DUBAI", _weather("Dubai"));
        IntentCatalogFacet c = IntentCatalogFacet(diamond);
        assertEq(c.getIntentVersion("DUP_TEST_DUBAI"), 1);
        assertEq(c.getIntentVersion("DUP_TEST_NOPE"), 0, "not an intent");

        // The same content again (a catalog file run twice) starts nothing.
        c.addIntent("DUP_TEST_DUBAI", "Weather.", _weather("Dubai"));
        assertEq(c.getIntentVersion("DUP_TEST_DUBAI"), 1);

        // A changed spec is version 2; version 1 is still what it was.
        LibIntentCatalog.Spec memory edited = _weather("Dubai");
        edited.toleranceBps = 75;
        vm.expectEmit(true, false, false, true);
        emit IntentCatalogFacet.IntentVersioned(keccak256(bytes("DUP_TEST_DUBAI")), "DUP_TEST_DUBAI", 2);
        c.addIntent("DUP_TEST_DUBAI", "Weather.", edited);
        assertEq(c.getIntentVersion("DUP_TEST_DUBAI"), 2);
        assertEq(c.getIntentSpecAt("DUP_TEST_DUBAI", 1).toleranceBps, 50, "version 1 untouched");
        assertEq(c.getIntentSpecAt("DUP_TEST_DUBAI", 2).toleranceBps, 75);
        assertEq(c.getIntentSpec("DUP_TEST_DUBAI").toleranceBps, 75, "the current view is the latest");

        // A changed description alone is a version too.
        c.addIntent("DUP_TEST_DUBAI", "Weather, reworded.", edited);
        assertEq(c.getIntentVersion("DUP_TEST_DUBAI"), 3);
        assertEq(c.getIntentDescriptionAt("DUP_TEST_DUBAI", 1), "Weather.");
        assertEq(c.getIntentDescriptionAt("DUP_TEST_DUBAI", 2), "Weather.");
        assertEq(c.getIntentDescriptionAt("DUP_TEST_DUBAI", 3), "Weather, reworded.");
    }

    function test_version_unknownVersionsAndIntentsRevert() public {
        MinerRegistryFacet(diamond).addPrefix("DUP_TEST", 1);
        _register("DUP_TEST_DUBAI", _weather("Dubai"));
        vm.expectRevert("IntentCatalog: no such version");
        IntentCatalogFacet(diamond).getIntentSpecAt("DUP_TEST_DUBAI", 2);
        vm.expectRevert("IntentCatalog: no such version");
        IntentCatalogFacet(diamond).getIntentSpecAt("DUP_TEST_DUBAI", 0);
        vm.expectRevert("IntentCatalog: no such intent");
        IntentCatalogFacet(diamond).getIntentDescriptionAt("DUP_TEST_NOPE", 1);
    }

    function test_version_aRemovedIntentStartsAgainAtOne() public {
        MinerRegistryFacet(diamond).addPrefix("DUP_TEST", 1);
        _cutRemoveIntent();
        _register("DUP_TEST_DUBAI", _weather("Dubai"));
        LibIntentCatalog.Spec memory edited = _weather("Dubai");
        edited.toleranceBps = 75;
        IntentCatalogFacet(diamond).addIntent("DUP_TEST_DUBAI", "Weather.", edited);
        assertEq(IntentCatalogFacet(diamond).getIntentVersion("DUP_TEST_DUBAI"), 2);
        MinerRegistryFacet(diamond).removeIntent("DUP_TEST_DUBAI");
        assertEq(IntentCatalogFacet(diamond).getIntentVersion("DUP_TEST_DUBAI"), 0);
        IntentCatalogFacet(diamond).addIntent("DUP_TEST_DUBAI", "Weather.", _weather("Dubai"));
        assertEq(IntentCatalogFacet(diamond).getIntentVersion("DUP_TEST_DUBAI"), 1);
        assertEq(IntentCatalogFacet(diamond).getIntentSpecAt("DUP_TEST_DUBAI", 1).toleranceBps, 50);
    }

    function test_version_theCreatorCannotEditOnlyTheAdminCan() public {
        MinerRegistryFacet(diamond).addPrefix("DUP_TEST", 1);
        _register("DUP_TEST_DUBAI", _weather("Dubai"));
        LibIntentCatalog.Spec memory edited = _weather("Dubai");
        edited.toleranceBps = 75;
        vm.prank(proposer);
        vm.expectRevert("IntentCatalog: intent exists");
        IntentCatalogFacet(diamond).registerIntent("DUP_TEST_DUBAI", "Weather.", edited);
        vm.prank(proposer);
        vm.expectRevert("not the owner");
        IntentCatalogFacet(diamond).addIntent("DUP_TEST_DUBAI", "Weather.", edited);
    }

    // ── suspend / resume ────────────────────────────────────────────────

    function test_suspend_adminOnlyAndReversible() public {
        MinerRegistryFacet(diamond).addPrefix("DUP_TEST", 1);
        _register("DUP_TEST_DUBAI", _weather("Dubai"));
        IntentCatalogFacet c = IntentCatalogFacet(diamond);
        assertFalse(c.isIntentSuspended("DUP_TEST_DUBAI"));

        vm.prank(proposer); // not even the creator
        vm.expectRevert("not the owner");
        c.suspendIntent("DUP_TEST_DUBAI");

        bytes32 id = keccak256(bytes("DUP_TEST_DUBAI"));
        vm.expectEmit(true, true, false, true, diamond);
        emit IntentCatalogFacet.IntentSuspended(id, "DUP_TEST_DUBAI", address(this));
        c.suspendIntent("DUP_TEST_DUBAI");
        assertTrue(c.isIntentSuspended("DUP_TEST_DUBAI"));
        vm.expectRevert("IntentCatalog: already suspended");
        c.suspendIntent("DUP_TEST_DUBAI");
        // History stays: still an intent, same version and spec.
        assertEq(c.getIntentVersion("DUP_TEST_DUBAI"), 1);

        vm.expectEmit(true, true, false, true, diamond);
        emit IntentCatalogFacet.IntentResumed(id, "DUP_TEST_DUBAI", address(this));
        c.resumeIntent("DUP_TEST_DUBAI");
        assertFalse(c.isIntentSuspended("DUP_TEST_DUBAI"));
        vm.expectRevert("IntentCatalog: not suspended");
        c.resumeIntent("DUP_TEST_DUBAI");
    }

    function test_suspend_onlyAnExistingIntent_andRemovalClearsIt() public {
        MinerRegistryFacet(diamond).addPrefix("DUP_TEST", 1);
        vm.expectRevert("IntentCatalog: no such intent");
        IntentCatalogFacet(diamond).suspendIntent("DUP_TEST_NOPE");

        _cutRemoveIntent();
        _register("DUP_TEST_DUBAI", _weather("Dubai"));
        IntentCatalogFacet(diamond).suspendIntent("DUP_TEST_DUBAI");
        MinerRegistryFacet(diamond).removeIntent("DUP_TEST_DUBAI");
        IntentCatalogFacet(diamond).addIntent("DUP_TEST_DUBAI", "Weather.", _weather("Dubai"));
        assertFalse(IntentCatalogFacet(diamond).isIntentSuspended("DUP_TEST_DUBAI"), "a new life starts live");
    }

    // ── bootstrap evaluator (MN-007) ────────────────────────────────────

    function test_bootstrapEvaluator_adminApprovesAndRevokes() public {
        LibIntentCatalog.Spec memory none;
        vm.prank(proposer);
        IntentCatalogFacet(diamond).registerIntent(REGISTERED, "Weather in Paris, a judgment intent.", none);
        IntentCatalogFacet c = IntentCatalogFacet(diamond);
        assertFalse(c.hasBootstrapEvaluator(REGISTERED));

        vm.prank(proposer); // the creator cannot approve their own
        vm.expectRevert("not the owner");
        c.approveBootstrapEvaluator(REGISTERED);
        vm.expectRevert("IntentCatalog: no such intent");
        c.approveBootstrapEvaluator("BOND_TEST_NOPE");
        vm.expectRevert("IntentCatalog: not approved");
        c.revokeBootstrapEvaluator(REGISTERED);

        vm.expectEmit(true, true, false, true, diamond);
        emit IntentCatalogFacet.BootstrapEvaluatorApproved(keccak256(bytes(REGISTERED)), REGISTERED, address(this));
        c.approveBootstrapEvaluator(REGISTERED);
        assertTrue(c.hasBootstrapEvaluator(REGISTERED));
        vm.expectRevert("IntentCatalog: already approved");
        c.approveBootstrapEvaluator(REGISTERED);

        vm.expectEmit(true, true, false, true, diamond);
        emit IntentCatalogFacet.BootstrapEvaluatorRevoked(keccak256(bytes(REGISTERED)), REGISTERED, address(this));
        c.revokeBootstrapEvaluator(REGISTERED);
        assertFalse(c.hasBootstrapEvaluator(REGISTERED));
    }

    function test_bootstrapEvaluator_removalClearsIt() public {
        LibIntentCatalog.Spec memory none;
        _cutRemoveIntent();
        vm.prank(proposer);
        IntentCatalogFacet(diamond).registerIntent(REGISTERED, "Weather in Paris, a judgment intent.", none);
        IntentCatalogFacet(diamond).approveBootstrapEvaluator(REGISTERED);
        MinerRegistryFacet(diamond).removeIntent(REGISTERED);
        IntentCatalogFacet(diamond).addIntent(REGISTERED, "Weather in Paris, a judgment intent.", none); // only the admin re-adds a removed name
        assertFalse(IntentCatalogFacet(diamond).hasBootstrapEvaluator(REGISTERED), "a new life starts unapproved");
    }

    // ── indexIntents (the backfill after upgrading a diamond that has intents) ──

    function test_index_adminOnlyAndSafeToRunTwice() public {
        MinerRegistryFacet(diamond).addPrefix("DUP_TEST", 1);
        _register("DUP_TEST_DUBAI", _weather("Dubai"));
        string[] memory one = new string[](1);
        one[0] = "DUP_TEST_DUBAI";
        IntentCatalogFacet(diamond).indexIntents(one);
        IntentCatalogFacet(diamond).indexIntents(one);
        bytes32 fp = IntentCatalogFacet(diamond).specFingerprint("DUP_TEST_X", "Weather.", _weather("Dubai"));
        assertEq(IntentCatalogFacet(diamond).intentWithSpec(fp), keccak256(bytes("DUP_TEST_DUBAI")));

        vm.prank(proposer);
        vm.expectRevert("not the owner");
        IntentCatalogFacet(diamond).indexIntents(one);
        string[] memory nope = new string[](1);
        nope[0] = "DUP_TEST_NOPE";
        vm.expectRevert("MinerRegistryFacet: intent not present");
        IntentCatalogFacet(diamond).indexIntents(nope);
    }

    /// The backfill's real job: an intent the fingerprint index never saw.
    function test_index_fillsAnIntentTheIndexMissed() public {
        MinerRegistryFacet(diamond).addPrefix("DUP_TEST", 1);
        _register("DUP_TEST_DUBAI", _weather("Dubai"));
        bytes32 fp = IntentCatalogFacet(diamond).specFingerprint("DUP_TEST_X", "Weather.", _weather("Dubai"));
        // Forget it, as a diamond upgraded from before the index would.
        bytes32 slot = keccak256(abi.encode(fp, uint256(LibIntentCatalog.POSITION) + _SPEC_OWNER_FIELD));
        vm.store(diamond, slot, bytes32(0));
        assertEq(IntentCatalogFacet(diamond).intentWithSpec(fp), bytes32(0));
        string[] memory one = new string[](1);
        one[0] = "DUP_TEST_DUBAI";
        IntentCatalogFacet(diamond).indexIntents(one);
        assertEq(IntentCatalogFacet(diamond).intentWithSpec(fp), keccak256(bytes("DUP_TEST_DUBAI")));
    }

    function test_retire_notAfterTheWindow() public {
        _registerReady();
        LibIntentCatalog.Spec memory none;
        vm.prank(proposer);
        IntentCatalogFacet(diamond).registerIntent(REGISTERED, "Weather in Paris.", none);
        vm.warp(block.timestamp + 7 days + 1);
        vm.prank(proposer);
        vm.expectRevert("IntentCatalog: retire window over");
        IntentCatalogFacet(diamond).retireIntent(REGISTERED);
        assertTrue(_isLive(REGISTERED));
    }
}
