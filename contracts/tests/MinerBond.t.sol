// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";
import "@openzeppelin/contracts/utils/Strings.sol";

/// The miner registration bond: fixed in USD, paid in USDC (Ahmed, 2026-11-05).
contract MinerBondTest is FlywheelFixture {
    address internal miner = address(0x3131);
    uint256 internal yamlNonce;
    /// The maxBond the relay signature helpers sign (audit #17).
    uint256 internal sigMaxBond = type(uint256).max;

    function setUp() public override {
        super.setUp();
        // Open for test_bond_importIsPaidByTheAdminForTheOwner; every
        // registration path closes it first (_openRegistration).
        _cutMinerRegistry(false);
    }

    // ── Helpers ──────────────────────────────────────────────────────────────

    function _genesis() internal pure returns (LibMinerBond.Params memory) {
        return LibMinerBond.Params({
            baseUsd: 1_000_000, additionalUsd: 100_000, bulkUsd: 70_000, fullPriceIntents: 9, releaseDelay: 0
        });
    }

    function _setParams(LibMinerBond.Params memory p) internal {
        MinerRegistryFacet(diamond).setMinerBondParams(p);
    }

    function _ready() internal {
        _setParams(_genesis());
    }

    function _intents(uint256 n) internal pure returns (string[] memory s) {
        s = new string[](n);
        for (uint256 i = 0; i < n; i++) {
            s[i] = string.concat("INTENT_", Strings.toString(i));
        }
    }

    function _fund(address who, uint256 amount) internal {
        usdc.mint(who, amount);
        vm.prank(who);
        usdc.approve(diamond, type(uint256).max);
    }

    function _register(address who, string[] memory intents) internal returns (uint256) {
        _openRegistration();
        vm.prank(who);
        return MinerRegistryFacet(diamond).registerMiner("ipfs://miner", bytes32(++yamlNonce), who, 10_000, intents);
    }

    function _update(address who, uint256 id, string[] memory intents) internal returns (uint256) {
        _openRegistration();
        vm.prank(who);
        return MinerRegistryFacet(diamond).updateMiner(id, "ipfs://miner", bytes32(++yamlNonce), who, 10_000, intents);
    }

    function _quote(uint256 n) internal view returns (uint256 usd, uint256 m) {
        return MinerRegistryFacet(diamond).quoteMinerBond(n);
    }

    // ── The formula ──────────────────────────────────────────────────────────

    /// Ahmed's numbers: $1 for 1 intent, $1.87 for 10, $8.17 for 100.
    function test_bond_usdFollowsTheFormula() public {
        _ready();
        uint256[6] memory n = [uint256(1), 2, 9, 10, 11, 100];
        uint256[6] memory usd = [uint256(1_000_000), 1_100_000, 1_800_000, 1_870_000, 1_940_000, 8_170_000];
        for (uint256 i = 0; i < n.length; i++) {
            (uint256 got,) = _quote(n[i]);
            assertEq(got, usd[i], "Bond_USD");
        }
    }

    // ── Registration ─────────────────────────────────────────────────────────

    function test_bond_registrationPaysAndTheDiamondHoldsIt() public {
        _ready();
        _fund(miner, 100e6);
        (uint256 usd, uint256 m) = _quote(10);
        uint256 before = usdc.balanceOf(diamond);
        uint256 id = _register(miner, _intents(10));
        assertEq(usdc.balanceOf(miner), 100e6 - m, "miner paid the quote");
        assertEq(usdc.balanceOf(diamond), before + m, "diamond holds it");
        (uint256 bUsd, uint256 bM) = MinerRegistryFacet(diamond).minerBond(id);
        assertEq(bUsd, usd);
        assertEq(bM, m);
    }

    function test_bond_noMachinaNoRegistration() public {
        _openRegistration();
        _ready();
        vm.prank(miner);
        usdc.approve(diamond, type(uint256).max);
        vm.prank(miner);
        vm.expectRevert();
        MinerRegistryFacet(diamond).registerMiner("ipfs://miner", bytes32(uint256(1)), miner, 10_000, _intents(1));
    }

    function test_bond_duplicateIntentReverts() public {
        _openRegistration();
        _ready();
        _fund(miner, 100e6);
        string[] memory s = _intents(3);
        s[2] = s[0];
        vm.prank(miner);
        vm.expectRevert(bytes("MinerRegistryFacet: duplicate intent"));
        MinerRegistryFacet(diamond).registerMiner("ipfs://miner", bytes32(uint256(1)), miner, 10_000, s);
    }

    /// Two registrations of 5 pay two base bonds: $2.80 against $1.87 for one of 10.
    // ── One bond per miner across its registrations ─────────────────────────

    /// Ahmed, 2026-10-14: an additional registration pays only the increase,
    /// never another base bond.
    function test_bond_secondRegistrationPaysOnlyTheIncrease() public {
        _ready();
        _fund(miner, 100e6);
        _register(miner, _intents(5));
        (, uint256 usd5, uint256 held5) = MinerRegistryFacet(diamond).minerBondOf(miner);
        assertEq(usd5, 1_400_000);
        uint256 before = usdc.balanceOf(miner);
        uint256 id2 = _register(miner, _intents(5));
        (uint256 intents, uint256 usd, uint256 held) = MinerRegistryFacet(diamond).minerBondOf(miner);
        assertEq(intents, 10);
        assertEq(usd, 1_870_000, "the bond for 10 intents, not 2 x $1.40");
        assertEq(before - usdc.balanceOf(miner), held - held5, "paid only the $0.47 increase");
        (uint256 viaId,) = MinerRegistryFacet(diamond).minerBond(id2);
        assertEq(viaId, usd, "a registration reports its owner's bond");
    }

    // LibMinerBond.Layout slots: 1 usd, 2 usdc, 5 total, 8 minerIntents,
    // 11 countedIntents (mappings keyed by id or miner).
    function _bondSlot(uint256 field) internal pure returns (uint256) {
        return uint256(LibMinerBond.POSITION) + field;
    }

    function _at(uint256 field, bytes32 key) internal pure returns (bytes32) {
        return keccak256(abi.encode(key, _bondSlot(field)));
    }

    /// A registration bonded before the per-miner bond (its own usd/usdc,
    /// not counted in the miner's intents) joins the miner's bond on its next
    /// change: here an in-place update to the same 5 intents costs nothing,
    /// and the old USDC now backs the miner's bond (fromId == toId).
    function test_bond_legacyRegistrationBondFoldsIn() public {
        _fund(miner, 100e6);
        uint256 id = _register(miner, _intents(5)); // bond off: nothing paid
        _setParams(_genesis());
        uint256 held = 3e6; // what it paid back then
        usdc.mint(diamond, held);
        vm.store(diamond, _at(1, bytes32(id)), bytes32(uint256(1_400_000)));
        vm.store(diamond, _at(2, bytes32(id)), bytes32(held));
        vm.store(diamond, bytes32(_bondSlot(5)), bytes32(uint256(vm.load(diamond, bytes32(_bondSlot(5)))) + held));
        vm.store(diamond, _at(11, bytes32(id)), bytes32(0));
        vm.store(diamond, _at(8, bytes32(uint256(uint160(miner)))), bytes32(0));
        (uint256 legacyUsd, uint256 legacyHeld) = MinerRegistryFacet(diamond).minerBond(id);
        assertEq(legacyUsd, 1_400_000);
        assertEq(legacyHeld, held);

        uint256 before = usdc.balanceOf(miner);
        assertEq(_update(miner, id, _intents(5)), id, "same id");
        assertEq(usdc.balanceOf(miner), before, "the legacy bond already covers it");
        (uint256 intents, uint256 usd, uint256 m) = MinerRegistryFacet(diamond).minerBondOf(miner);
        assertEq(intents, 5);
        assertEq(usd, 1_400_000);
        assertEq(m, held, "the old USDC now backs the miner's bond");
        assertEq(vm.load(diamond, _at(1, bytes32(id))), bytes32(0), "the legacy usd is folded");
        assertEq(vm.load(diamond, _at(2, bytes32(id))), bytes32(0), "the legacy USDC is folded");
        (uint256 viaId,) = MinerRegistryFacet(diamond).minerBond(id);
        assertEq(viaId, usd, "the id now reports the miner's bond");
    }

    /// Splitting intents across registrations changes nothing.
    function test_bond_splittingChangesNothing() public {
        _ready();
        address other = address(0x0717E5);
        _fund(miner, 100e6);
        _fund(other, 100e6);
        _register(miner, _intents(10));
        _register(other, _intents(5));
        _register(other, _intents(5));
        (, uint256 one,) = MinerRegistryFacet(diamond).minerBondOf(miner);
        (, uint256 split,) = MinerRegistryFacet(diamond).minerBondOf(other);
        assertEq(split, one);
    }

    function test_bond_endingOneRegistrationReleasesItsShare() public {
        _ready();
        _fund(miner, 100e6);
        _register(miner, _intents(5));
        uint256 id2 = _register(miner, _intents(5));
        (, uint256 usd10, uint256 held10) = MinerRegistryFacet(diamond).minerBondOf(miner);
        vm.prank(miner);
        MinerRegistryFacet(diamond).deregisterMiner(id2);
        (uint256 intents, uint256 usd, uint256 held) = MinerRegistryFacet(diamond).minerBondOf(miner);
        assertEq(intents, 5);
        assertEq(usd, 1_400_000);
        (uint256 released,) = MinerRegistryFacet(diamond).releasedMinerBond(miner);
        assertEq(released, held10 * (usd10 - usd) / usd10, "its share, pro rata");
        assertEq(held + released, held10);
    }

    /// After a price rise, ending a registration still only releases: it
    /// never pulls USDC (here the miner has no allowance left at all).
    function test_bond_endingNeverCostsAfterAPriceRise() public {
        _ready();
        _fund(miner, 100e6);
        _register(miner, _intents(5));
        uint256 id2 = _register(miner, _intents(5));
        LibMinerBond.Params memory p = _genesis();
        p.baseUsd = 5_000_000;
        _setParams(p);
        vm.prank(miner);
        usdc.approve(diamond, 0);
        uint256 before = usdc.balanceOf(miner);
        vm.prank(miner);
        MinerRegistryFacet(diamond).deregisterMiner(id2);
        assertEq(usdc.balanceOf(miner), before);
        (, uint256 usd,) = MinerRegistryFacet(diamond).minerBondOf(miner);
        assertEq(usd, 1_870_000, "kept as it was; the new price applies at the next addition");
    }

    // ── Changes ──────────────────────────────────────────────────────────────

    /// 10 → 100 intents pays $6.30, not another base bond; the id stays.
    function test_bond_growingPaysOnlyTheDifference() public {
        _ready();
        _fund(miner, 100e6);
        uint256 id = _register(miner, _intents(10));
        (, uint256 held) = MinerRegistryFacet(diamond).minerBond(id);
        (uint256 diffUsd,) = _quote(100);
        diffUsd -= 1_870_000;
        assertEq(diffUsd, 6_300_000);
        uint256 payFor630 = diffUsd;

        uint256 bal = usdc.balanceOf(miner);
        assertEq(_update(miner, id, _intents(100)), id, "same id");
        assertEq(bal - usdc.balanceOf(miner), payFor630, "paid only the difference");
        (uint256 u, uint256 m) = MinerRegistryFacet(diamond).minerBond(id);
        assertEq(u, 8_170_000);
        assertEq(m, held + payFor630);
    }

    /// 10 → 1 intent releases (1.87 − 1.00)/1.87 of the USDC held, and needs
    /// no price: a price outage cannot hold a bond.
    function test_bond_shrinkingReleasesProRataWithoutAPrice() public {
        _ready();
        _fund(miner, 100e6);
        uint256 id = _register(miner, _intents(10));
        (, uint256 held) = MinerRegistryFacet(diamond).minerBond(id);

        uint256 newId = _update(miner, id, _intents(1));
        uint256 out = (held * 870_000) / 1_870_000;
        (uint256 u, uint256 m) = MinerRegistryFacet(diamond).minerBond(newId);
        assertEq(u, 1_000_000);
        assertEq(m, held - out);
        (uint256 rel,) = MinerRegistryFacet(diamond).releasedMinerBond(miner);
        assertEq(rel, out);

        uint256 bal = usdc.balanceOf(miner);
        vm.prank(miner);
        MinerRegistryFacet(diamond).withdrawMinerBond();
        assertEq(usdc.balanceOf(miner), bal + out);
    }

    /// Deregistering releases the whole bond; it unlocks after the delay.
    function test_bond_deregisterReleasesItAllAfterTheDelay() public {
        _ready();
        LibMinerBond.Params memory p = _genesis();
        p.releaseDelay = 1 days;
        _setParams(p);
        _fund(miner, 100e6);
        uint256 id = _register(miner, _intents(10));
        (, uint256 held) = MinerRegistryFacet(diamond).minerBond(id);

        vm.prank(miner);
        MinerRegistryFacet(diamond).deregisterMiner(id);
        vm.prank(miner);
        vm.expectRevert(bytes("bond still locked"));
        MinerRegistryFacet(diamond).withdrawMinerBond();

        vm.warp(vm.getBlockTimestamp() + 1 days);
        vm.prank(miner);
        assertEq(MinerRegistryFacet(diamond).withdrawMinerBond(), held);
        assertEq(usdc.balanceOf(miner), 100e6, "every wei back");
        vm.prank(miner);
        vm.expectRevert(bytes("no released bond"));
        MinerRegistryFacet(diamond).withdrawMinerBond();
    }

    /// Audit L1: a later release must not re-lock USDC whose wait is over.
    function test_bond_laterReleaseKeepsEarlierUnlockedUsdcWithdrawable() public {
        _ready();
        LibMinerBond.Params memory p = _genesis();
        p.releaseDelay = 1 days;
        _setParams(p);
        _fund(miner, 100e6);
        uint256 id = _register(miner, _intents(10));
        _update(miner, id, _intents(1)); // shrinks: first release
        (uint256 first,) = MinerRegistryFacet(diamond).releasedMinerBond(miner);
        assertGt(first, 0);

        vm.warp(vm.getBlockTimestamp() + 1 days); // the first release is open
        vm.prank(miner);
        MinerRegistryFacet(diamond).deregisterMiner(id); // second release, new 1-day wait
        (uint256 all,) = MinerRegistryFacet(diamond).releasedMinerBond(miner);

        vm.prank(miner);
        assertEq(MinerRegistryFacet(diamond).withdrawMinerBond(), first, "the open part is paid now");
        vm.prank(miner);
        vm.expectRevert(bytes("bond still locked"));
        MinerRegistryFacet(diamond).withdrawMinerBond();

        vm.warp(vm.getBlockTimestamp() + 1 days);
        vm.prank(miner);
        assertEq(MinerRegistryFacet(diamond).withdrawMinerBond(), all - first, "the rest after its own wait");
        assertEq(usdc.balanceOf(miner), 100e6, "every wei back");
    }

    // ── The reference price ──────────────────────────────────────────────────

    // ── Governance ───────────────────────────────────────────────────────────

    function test_bond_offRegistersFreeWithoutAPool() public {
        _register(miner, _intents(10));
        (uint256 u, uint256 m) = MinerRegistryFacet(diamond).minerBond(1);
        assertEq(u + m, 0);
    }

    /// New parameters apply from a registration's next change.
    function test_bond_newParamsAreProspective() public {
        _ready();
        _fund(miner, 100e6);
        uint256 id = _register(miner, _intents(10));
        (, uint256 held) = MinerRegistryFacet(diamond).minerBond(id);
        LibMinerBond.Params memory p = _genesis();
        p.baseUsd = 2_000_000;
        _setParams(p);
        (uint256 u, uint256 m) = MinerRegistryFacet(diamond).minerBond(id);
        assertEq(u, 1_870_000, "untouched until it changes");
        assertEq(m, held);
        uint256 newId = _update(miner, id, _intents(10));
        (u,) = MinerRegistryFacet(diamond).minerBond(newId);
        assertEq(u, 2_870_000, "the change pays the new base");
    }

    function test_bond_onlyAnOwnerSetsParams() public {
        vm.prank(miner);
        vm.expectRevert();
        MinerRegistryFacet(diamond).setMinerBondParams(_genesis());
        LibMinerBond.Params memory p = _genesis();
        p.fullPriceIntents = 0;
        vm.expectRevert(bytes("fullPriceIntents below 1"));
        MinerRegistryFacet(diamond).setMinerBondParams(p);
    }

    /// rescueERC20 cannot take bonded USDC.
    function test_bond_rescueCannotTakeIt() public {
        _ready();
        uint256 before = TreasuryFacet(diamond).rescuableBalance(address(usdc));
        _fund(miner, 100e6);
        _register(miner, _intents(100));
        assertEq(TreasuryFacet(diamond).rescuableBalance(address(usdc)), before);
    }

    /// One registration declaring 100 intents, measured.
    function test_bond_gasFor100Intents() public {
        _ready();
        _fund(miner, 100e6);
        string[] memory s = _intents(100);
        uint256 g = gasleft();
        _register(miner, s);
        emit log_named_uint("gas, register 100 intents with a bond", g - gasleft());
        assertLt(g - gasleft(), 16_777_216, "fits one transaction");
    }

    // ── Migration and relaying ───────────────────────────────────────────────

    /// A miner copied from another deployment gets its bond from the admin, in
    /// the owner's name: the owner pays nothing, and ending the copy releases
    /// the USDC to the owner, who can withdraw it.
    function test_bond_importIsPaidByTheAdminForTheOwner() public {
        _ready();
        _fund(address(this), 100e6); // the admin
        uint256 adminBefore = usdc.balanceOf(address(this));
        LibMigrationOps.MinerImport[] memory batch = new LibMigrationOps.MinerImport[](1);
        batch[0] = LibMigrationOps.MinerImport({
            registrationId: 7,
            miner: miner,
            yamlUrl: "ipfs://miner",
            yamlHash: bytes32(++yamlNonce),
            feeAddress: miner,
            minPriceUsdc: 10_000,
            supportedIntents: _intents(3)
        });
        (uint256 usd, uint256 m) = _quote(3);
        uint256 held = usdc.balanceOf(diamond);
        MinerRegistryFacet(diamond).importMiners(batch);
        assertEq(usdc.balanceOf(address(this)), adminBefore - m, "the admin paid the bond");
        assertEq(usdc.balanceOf(miner), 0, "the owner paid nothing");
        assertEq(usdc.balanceOf(diamond), held + m, "the diamond holds it");
        (uint256 bUsd, uint256 bM) = MinerRegistryFacet(diamond).minerBond(7);
        assertEq(bUsd, usd);
        assertEq(bM, m);

        vm.prank(miner);
        MinerRegistryFacet(diamond).deregisterMiner(7);
        (uint256 released,) = MinerRegistryFacet(diamond).releasedMinerBond(miner);
        assertEq(released, m, "released to the owner");
        vm.prank(miner);
        MinerRegistryFacet(diamond).withdrawMinerBond();
        assertEq(usdc.balanceOf(miner), m, "the owner withdrew it");
    }

    /// updateMinerFor: the miner pays a bond increase, never the relayer, even
    /// a relayer with USDC approved to the diamond.
    function test_bond_relayedUpdateIsPaidByTheMiner() public {
        _ready();
        uint256 key = 0xB0B0;
        address signer = vm.addr(key);
        address relayer = address(0x7E1A);
        _fund(signer, 100e6);
        _fund(relayer, 100e6);
        uint256 id = _register(signer, _intents(1));

        string[] memory three = _intents(3);
        bytes32 yaml = bytes32(++yamlNonce);
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _updateMinerSig(key, signer, id, yaml, three, deadline);
        uint256 before = usdc.balanceOf(signer);
        uint256 held = usdc.balanceOf(diamond);
        vm.prank(relayer);
        MinerRegistryFacet(diamond).updateMinerFor(
            signer, id, "ipfs://miner", yaml, signer, 10_000, three, sigMaxBond, deadline, sig
        );

        assertEq(usdc.balanceOf(relayer), 100e6, "the relayer paid nothing");
        uint256 paid = before - usdc.balanceOf(signer);
        assertGt(paid, 0, "the miner paid the increase");
        assertEq(usdc.balanceOf(diamond) - held, paid);
    }

    /// registerMinerFor: the signer pays the bond, never the relayer, even a
    /// relayer with USDC approved to the diamond.
    function test_bond_relayedRegistrationIsPaidByTheMiner() public {
        _openRegistration();
        _ready();
        uint256 key = 0xB0B1;
        address signer = vm.addr(key);
        address relayer = address(0x7E1B);
        _fund(signer, 100e6);
        _fund(relayer, 100e6);

        string[] memory two = _intents(2);
        bytes32 yaml = bytes32(++yamlNonce);
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _registerMinerSig(key, signer, yaml, two, deadline);
        (, uint256 want) = _quote(2);
        uint256 before = usdc.balanceOf(signer);
        vm.prank(relayer);
        MinerRegistryFacet(diamond).registerMinerFor(signer, "ipfs://miner", yaml, signer, 10_000, two, sigMaxBond, deadline, sig);

        assertEq(usdc.balanceOf(relayer), 100e6, "the relayer paid nothing");
        assertGt(want, 0);
        assertEq(before - usdc.balanceOf(signer), want, "the signer paid the bond");
    }

    /// Audit #17: a relayer can't hold a signature until the bond costs more
    /// USDC than the miner signed for.
    function test_bond_relayedRegistrationAboveSignedMaxBondReverts() public {
        _openRegistration();
        _ready();
        uint256 key = 0xB0B2;
        address signer = vm.addr(key);
        _fund(signer, 100e6);
        string[] memory two = _intents(2);
        bytes32 yaml = bytes32(++yamlNonce);
        uint256 deadline = block.timestamp + 1 hours;
        (, uint256 want) = _quote(2);

        sigMaxBond = want - 1;
        bytes memory sig = _registerMinerSig(key, signer, yaml, two, deadline);
        vm.expectRevert("bond above maxBond");
        MinerRegistryFacet(diamond).registerMinerFor(signer, "ipfs://miner", yaml, signer, 10_000, two, sigMaxBond, deadline, sig);

        sigMaxBond = want;
        sig = _registerMinerSig(key, signer, yaml, two, deadline);
        MinerRegistryFacet(diamond).registerMinerFor(signer, "ipfs://miner", yaml, signer, 10_000, two, sigMaxBond, deadline, sig);
    }

    function test_bond_relayedUpdateAboveSignedMaxBondReverts() public {
        _ready();
        uint256 key = 0xB0B3;
        address signer = vm.addr(key);
        _fund(signer, 100e6);
        uint256 id = _register(signer, _intents(1));
        string[] memory three = _intents(3);
        bytes32 yaml = bytes32(++yamlNonce);
        uint256 deadline = block.timestamp + 1 hours;

        sigMaxBond = 0; // the increase costs more than nothing
        bytes memory sig = _updateMinerSig(key, signer, id, yaml, three, deadline);
        vm.expectRevert("bond above maxBond");
        MinerRegistryFacet(diamond).updateMinerFor(signer, id, "ipfs://miner", yaml, signer, 10_000, three, sigMaxBond, deadline, sig);
    }

    /// Audit L2: a miner who acts directly voids the signatures it handed a
    /// relayer, so a held RegisterMiner can't re-register it (and take a bond)
    /// after it registered and left on its own.
    function test_directRegisterAndDeregisterVoidAHeldSignature() public {
        _ready();
        uint256 key = 0xB0B4;
        address signer = vm.addr(key);
        _fund(signer, 100e6);
        string[] memory two = _intents(2);
        bytes32 yaml = bytes32(++yamlNonce);
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _registerMinerSig(key, signer, yaml, two, deadline); // nonce 0, held by a relayer

        uint256 id = _register(signer, two);
        vm.prank(signer);
        MinerRegistryFacet(diamond).deregisterMiner(id);

        vm.expectRevert("LibMetaTx: bad signature");
        MinerRegistryFacet(diamond).registerMinerFor(signer, "ipfs://miner", yaml, signer, 10_000, two, sigMaxBond, deadline, sig);
    }

    /// The miner's EIP-712 RegisterMiner signature (first nonce) for registerMinerFor.
    function _registerMinerSig(uint256 key, address who, bytes32 yaml, string[] memory intents, uint256 deadline)
        internal
        view
        returns (bytes memory)
    {
        bytes32[] memory ih = new bytes32[](intents.length);
        for (uint256 i = 0; i < intents.length; i++) {
            ih[i] = keccak256(bytes(intents[i]));
        }
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(
                    "RegisterMiner(address miner,string yamlUrl,bytes32 yamlHash,address feeAddress,uint256 minPriceUsdc,string[] supportedIntents,uint256 maxBond,uint256 nonce,uint256 deadline)"
                ),
                who,
                keccak256(bytes("ipfs://miner")),
                yaml,
                who,
                uint256(10_000),
                keccak256(abi.encodePacked(ih)),
                sigMaxBond,
                uint256(0),
                deadline
            )
        );
        return _signTyped(key, structHash);
    }

    /// The miner's EIP-712 UpdateMiner signature (nonce 1) for updateMinerFor.
    function _updateMinerSig(
        uint256 key,
        address who,
        uint256 oldId,
        bytes32 yaml,
        string[] memory intents,
        uint256 deadline
    ) internal view returns (bytes memory) {
        bytes32[] memory ih = new bytes32[](intents.length);
        for (uint256 i = 0; i < intents.length; i++) {
            ih[i] = keccak256(bytes(intents[i]));
        }
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(
                    "UpdateMiner(address miner,uint256 oldRegistrationId,string yamlUrl,bytes32 yamlHash,address feeAddress,uint256 minPriceUsdc,string[] supportedIntents,uint256 maxBond,uint256 nonce,uint256 deadline)"
                ),
                who,
                oldId,
                keccak256(bytes("ipfs://miner")),
                yaml,
                who,
                uint256(10_000),
                keccak256(abi.encodePacked(ih)),
                sigMaxBond,
                uint256(1), // after the miner's direct registerMiner
                deadline
            )
        );
        return _signTyped(key, structHash);
    }

    /// `key`'s EIP-712 signature over `structHash` in the diamond's domain.
    function _signTyped(uint256 key, bytes32 structHash) internal view returns (bytes memory) {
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

}
