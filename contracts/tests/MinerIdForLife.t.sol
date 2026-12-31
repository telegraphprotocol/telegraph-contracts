// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";
import "../evm/facets/MinerLifecycleFacet.sol";
import "@openzeppelin/contracts/utils/Strings.sol";

/// A miner's registration id is for life (Ahmad / Umar, 1 Dec 2026): updateMiner
/// keeps it, its owner re-registers an ended id, and an ended id moves to
/// another wallet in two steps. Nobody else can take or steer an id.
contract MinerIdForLifeTest is FlywheelFixture {
    event MinerRegistered(
        uint256 indexed registrationId,
        address indexed miner,
        string yamlUrl,
        bytes32 yamlHash,
        address feeAddress,
        uint256 minPriceUsdc,
        string[] supportedIntents
    );
    event MinerDeregistered(uint256 indexed registrationId, address indexed miner);
    event MinerUpdated(uint256 indexed oldRegistrationId, uint256 indexed newRegistrationId, address indexed miner);
    event MinerBondSet(uint256 indexed registrationId, address indexed miner, uint256 usd, uint256 usdc);
    event MinerTransferOffered(uint256 indexed registrationId, address indexed from, address indexed to);
    event MinerTransferred(uint256 indexed registrationId, address indexed from, address indexed to);

    uint256 internal constant KEY_A = 0xA11A;
    uint256 internal constant KEY_B = 0xB22B;
    address internal a; // first owner
    address internal b; // recipient
    address internal mallory = address(0xBAD);
    address internal relayer = address(0x7E1A);
    uint256 internal yamlNonce;
    uint256 internal sigMaxBond = type(uint256).max;

    function setUp() public override {
        super.setUp();
        _cutMinerRegistry(true);
        bytes4[] memory rq = new bytes4[](4);
        rq[0] = MinerRegistryFacet.requalifyMiner.selector;
        rq[1] = MinerRegistryFacet.minerCount.selector;
        rq[2] = MinerRegistryFacet.getDeregisteredIdCount.selector;
        rq[3] = MinerRegistryFacet.deregisterMinerFor.selector;
        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](2);
        cuts[0] = IDiamondCut.FacetCut(address(new MinerRegistryFacet()), IDiamondCut.FacetCutAction.Add, rq);
        cuts[1] = IDiamondCut.FacetCut(
            address(new MinerLifecycleFacet()), IDiamondCut.FacetCutAction.Add, FacetSelectors.getMinerLifecycleSelectors()
        );
        IDiamondCut(diamond).diamondCut(cuts, address(0), "");
        _setGenesisBond();
        a = vm.addr(KEY_A);
        b = vm.addr(KEY_B);
        _fund(a);
        _fund(b);
        _fund(mallory);
        _fund(relayer);
    }

    // ── Helpers ──────────────────────────────────────────────────────────────

    function _fund(address who) internal {
        usdc.mint(who, 100e6);
        vm.prank(who);
        usdc.approve(diamond, type(uint256).max);
    }

    function _intents(uint256 n) internal pure returns (string[] memory s) {
        s = new string[](n);
        for (uint256 i = 0; i < n; i++) {
            s[i] = string.concat("INTENT_", Strings.toString(i));
        }
    }

    function _reg(address who, uint256 n) internal returns (uint256) {
        vm.prank(who);
        return MinerRegistryFacet(diamond).registerMiner("ipfs://m", bytes32(++yamlNonce), who, 10_000, _intents(n));
    }

    function _upd(address who, uint256 id, uint256 n) internal returns (uint256) {
        vm.prank(who);
        return MinerRegistryFacet(diamond).updateMiner(id, "ipfs://u", bytes32(++yamlNonce), who, 20_000, _intents(n));
    }

    function _dereg(address who, uint256 id) internal {
        vm.prank(who);
        MinerRegistryFacet(diamond).deregisterMiner(id);
    }

    function _rereg(address who, uint256 id, uint256 n) internal {
        vm.prank(who);
        MinerLifecycleFacet(diamond).reregisterMiner(id, "ipfs://r", bytes32(++yamlNonce), who, 30_000, _intents(n));
    }

    function _offer(address who, uint256 id, address to) internal {
        vm.prank(who);
        MinerLifecycleFacet(diamond).offerMiner(id, to);
    }

    function _accept(address who, uint256 id) internal {
        vm.prank(who);
        MinerLifecycleFacet(diamond).acceptMiner(id);
    }

    /// LibRegistrationAuth.Layout.migrationClosed (third slot) back to false.
    function _reopenMigration() internal {
        vm.store(diamond, bytes32(uint256(keccak256("telegraph.registrationauth.v1")) + 2), bytes32(0));
        assertTrue(MinerRegistryFacet(diamond).migrationOpen(), "flag layout");
    }

    function _owner(uint256 id) internal view returns (address o) {
        (o,,,,,,,) = MinerRegistryFacet(diamond).getMiner(id);
    }

    function _active(uint256 id) internal view returns (bool act) {
        (,,, act,,,,) = MinerRegistryFacet(diamond).getMiner(id);
    }

    /// a registers, ends, offers to b; b accepts.
    function _transferEnded(uint256 n) internal returns (uint256 id) {
        id = _reg(a, n);
        _dereg(a, id);
        _offer(a, id, b);
        _accept(b, id);
    }

    function _onIdDigest(bytes32 typehash, address who, uint256 id, bytes32 yaml, uint256 n, uint256 nonce, uint256 deadline)
        internal
        view
        returns (bytes32)
    {
        string[] memory s = _intents(n);
        bytes32[] memory ih = new bytes32[](n);
        for (uint256 i = 0; i < n; i++) {
            ih[i] = keccak256(bytes(s[i]));
        }
        return keccak256(
            abi.encode(
                typehash, who, id, keccak256(bytes("ipfs://r")), yaml, who, uint256(30_000),
                keccak256(abi.encodePacked(ih)), sigMaxBond, nonce, deadline
            )
        );
    }

    bytes32 internal constant REREG_TYPEHASH = keccak256(
        "ReregisterMiner(address miner,uint256 registrationId,string yamlUrl,bytes32 yamlHash,address feeAddress,uint256 minPriceUsdc,string[] supportedIntents,uint256 maxBond,uint256 nonce,uint256 deadline)"
    );
    bytes32 internal constant UPDATE_TYPEHASH = keccak256(
        "UpdateMiner(address miner,uint256 oldRegistrationId,string yamlUrl,bytes32 yamlHash,address feeAddress,uint256 minPriceUsdc,string[] supportedIntents,uint256 maxBond,uint256 nonce,uint256 deadline)"
    );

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

    function _reregFor(address who, uint256 id, bytes32 yaml, uint256 n, uint256 deadline, bytes memory sig) internal {
        vm.prank(relayer);
        MinerLifecycleFacet(diamond).reregisterMinerFor(
            who, id, "ipfs://r", yaml, who, 30_000, _intents(n), sigMaxBond, deadline, sig
        );
    }

    // ── updateMiner: in place, same id ───────────────────────────────────────

    function test_update_keepsIdCounterAndRewritesRecord() public {
        uint256 id = _reg(a, 3);
        uint256 count = MinerRegistryFacet(diamond).minerCount();
        uint256 dereg = MinerRegistryFacet(diamond).getDeregisteredIdCount();
        assertEq(_upd(a, id, 1), id, "same id returned");
        assertEq(MinerRegistryFacet(diamond).minerCount(), count, "counter untouched");
        assertEq(MinerRegistryFacet(diamond).getDeregisteredIdCount(), dereg, "not ended");
        (address o, string memory url, bytes32 h, bool act,, address fee, uint256 price, string[] memory s) =
            MinerRegistryFacet(diamond).getMiner(id);
        assertEq(o, a);
        assertEq(url, "ipfs://u");
        assertEq(h, bytes32(yamlNonce));
        assertTrue(act);
        assertEq(fee, a);
        assertEq(price, 20_000);
        assertEq(s.length, 1, "shorter intent list replaces the old one");
        // Update again, growing: still the same id.
        assertEq(_upd(a, id, 4), id);
        (,,,,,,, s) = MinerRegistryFacet(diamond).getMiner(id);
        assertEq(s.length, 4);
    }

    function test_update_eventsSayInPlaceAndNoDeregistration() public {
        uint256 id = _reg(a, 1);
        vm.roll(block.number + 1);
        vm.recordLogs();
        vm.expectEmit(true, true, false, false, diamond);
        emit MinerRegistered(id, a, "", bytes32(0), address(0), 0, new string[](0));
        vm.expectEmit(true, true, true, true, diamond);
        emit MinerUpdated(id, id, a);
        _upd(a, id, 2);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i = 0; i < logs.length; i++) {
            assertTrue(logs[i].topics[0] != MinerDeregistered.selector, "no MinerDeregistered on update");
        }
    }

    function test_update_bondFollowsIntents() public {
        uint256 id = _reg(a, 1);
        (, uint256 usd1, uint256 held1) = MinerRegistryFacet(diamond).minerBondOf(a);
        uint256 before = usdc.balanceOf(a);
        _upd(a, id, 3);
        (uint256 intents, uint256 usd3, uint256 held3) = MinerRegistryFacet(diamond).minerBondOf(a);
        assertEq(intents, 3, "counted once, not old + new");
        (uint256 q,) = MinerRegistryFacet(diamond).quoteMinerBond(3);
        assertEq(usd3, q);
        assertEq(before - usdc.balanceOf(a), held3 - held1, "paid only the difference");
        _upd(a, id, 1);
        (intents,,) = MinerRegistryFacet(diamond).minerBondOf(a);
        assertEq(intents, 1);
        (uint256 released,) = MinerRegistryFacet(diamond).releasedMinerBond(a);
        assertEq(released, held3 - held1, "shrinking releases the surplus");
        (uint256 bUsd,) = MinerRegistryFacet(diamond).minerBond(id);
        assertEq(bUsd, usd1);
    }

    function test_update_onlyTheOwnerOfAnActiveId() public {
        uint256 id = _reg(a, 1);
        vm.prank(mallory);
        vm.expectRevert(bytes("MinerRegistryFacet: not the registrant"));
        MinerRegistryFacet(diamond).updateMiner(id, "ipfs://x", bytes32(uint256(99)), mallory, 10_000, _intents(1));
        vm.prank(mallory);
        vm.expectRevert(bytes("MinerRegistryFacet: not found"));
        MinerRegistryFacet(diamond).updateMiner(id + 1, "ipfs://x", bytes32(uint256(99)), mallory, 10_000, _intents(1));
        _dereg(a, id);
        vm.prank(a);
        vm.expectRevert(bytes("MinerRegistryFacet: already deregistered"));
        MinerRegistryFacet(diamond).updateMiner(id, "ipfs://x", bytes32(uint256(99)), a, 10_000, _intents(1));
    }

    function test_updateFor_keepsIdAndNeedsTheOwnersFreshSignature() public {
        uint256 id = _reg(a, 1);
        bytes32 yaml = bytes32(uint256(777));
        uint256 deadline = block.timestamp + 1 hours;
        // Not the owner's key.
        bytes memory bad = _sign(KEY_B, _onIdDigest(UPDATE_TYPEHASH, a, id, yaml, 2, 0, deadline));
        vm.prank(relayer);
        vm.expectRevert(bytes("LibMetaTx: bad signature"));
        MinerRegistryFacet(diamond).updateMinerFor(a, id, "ipfs://r", yaml, a, 30_000, _intents(2), sigMaxBond, deadline, bad);
        // b signs for itself: not b's id.
        bytes memory other = _sign(KEY_B, _onIdDigest(UPDATE_TYPEHASH, b, id, yaml, 2, 0, deadline));
        vm.prank(relayer);
        vm.expectRevert(bytes("MinerRegistryFacet: not the registrant"));
        MinerRegistryFacet(diamond).updateMinerFor(b, id, "ipfs://r", yaml, b, 30_000, _intents(2), sigMaxBond, deadline, other);

        bytes memory sig = _sign(KEY_A, _onIdDigest(UPDATE_TYPEHASH, a, id, yaml, 2, 1, deadline));
        vm.prank(relayer);
        uint256 got = MinerRegistryFacet(diamond).updateMinerFor(
            a, id, "ipfs://r", yaml, a, 30_000, _intents(2), sigMaxBond, deadline, sig
        );
        assertEq(got, id);
        vm.roll(block.number + 1);
        vm.prank(relayer);
        vm.expectRevert(bytes("LibMetaTx: bad signature")); // replay: the nonce moved on
        MinerRegistryFacet(diamond).updateMinerFor(a, id, "ipfs://r", yaml, a, 30_000, _intents(2), sigMaxBond, deadline, sig);
    }

    // ── reregisterMiner: owner brings an ended id back ──────────────────────

    function test_reregister_sameIdBondPostedAgain() public {
        uint256 id = _reg(a, 2);
        _dereg(a, id);
        uint256 count = MinerRegistryFacet(diamond).minerCount();
        (, uint256 want) = MinerRegistryFacet(diamond).quoteMinerBond(2);
        uint256 before = usdc.balanceOf(a);
        vm.expectEmit(true, true, false, false, diamond);
        emit MinerRegistered(id, a, "", bytes32(0), address(0), 0, new string[](0));
        vm.expectEmit(true, true, false, false, diamond);
        emit MinerBondSet(id, a, 0, 0);
        _rereg(a, id, 2);
        assertTrue(_active(id));
        assertEq(MinerRegistryFacet(diamond).minerCount(), count, "no new id");
        assertEq(before - usdc.balanceOf(a), want, "bond posted as a registration");
        (uint256 intents,,) = MinerRegistryFacet(diamond).minerBondOf(a);
        assertEq(intents, 2);
        // And it can end and come back again; each ending is indexed.
        _dereg(a, id);
        _rereg(a, id, 1);
        assertTrue(_active(id));
        assertEq(MinerRegistryFacet(diamond).getDeregisteredIdCount(), 2);
    }

    function test_reregister_sameYamlHashInALaterBlock() public {
        vm.prank(a);
        uint256 id = MinerRegistryFacet(diamond).registerMiner("ipfs://m", bytes32(uint256(5)), a, 10_000, _intents(1));
        _dereg(a, id);
        vm.roll(block.number + 1);
        vm.prank(a);
        MinerLifecycleFacet(diamond).reregisterMiner(id, "ipfs://m", bytes32(uint256(5)), a, 10_000, _intents(1));
        assertTrue(_active(id));
    }

    // Talha 30 Dec #527: an old id's re-registration must not drop another id's lookup.
    function test_reregister_keepsAnotherIdsIntentLookup() public {
        bytes32 h = bytes32(uint256(7));
        vm.startPrank(a);
        uint256 id1 = MinerRegistryFacet(diamond).registerMiner("ipfs://m", h, a, 10_000, _intents(1));
        MinerRegistryFacet(diamond).deregisterMiner(id1);
        uint256 id2 = MinerRegistryFacet(diamond).registerMiner("ipfs://m", h, a, 10_000, _intents(1));
        vm.stopPrank();
        bytes32 key = keccak256(abi.encodePacked(a, h, block.number));
        vm.roll(block.number + 1);
        _rereg(a, id1, 1);
        bytes4[] memory sel = new bytes4[](1);
        sel[0] = IntentRegistryFacet.getEntitiesForIntent.selector;
        IDiamondCut.FacetCut[] memory cut = new IDiamondCut.FacetCut[](1);
        cut[0] = IDiamondCut.FacetCut(address(new IntentRegistryFacet()), IDiamondCut.FacetCutAction.Add, sel);
        IDiamondCut(diamond).diamondCut(cut, address(0), "");
        (uint256[] memory ids,) = IntentRegistryFacet(diamond).getEntitiesForIntent(key);
        assertEq(ids.length, 1);
        assertEq(ids[0], id2);
    }

    function test_reregister_onlyTheOwnerOfAnEndedId() public {
        uint256 id = _reg(a, 1);
        vm.prank(a);
        vm.expectRevert(bytes("MinerRegistryFacet: still active"));
        MinerLifecycleFacet(diamond).reregisterMiner(id, "ipfs://r", bytes32(uint256(9)), a, 10_000, _intents(1));
        _dereg(a, id);
        vm.prank(mallory);
        vm.expectRevert(bytes("MinerRegistryFacet: not the registrant"));
        MinerLifecycleFacet(diamond).reregisterMiner(id, "ipfs://r", bytes32(uint256(9)), mallory, 10_000, _intents(1));
        vm.prank(mallory);
        vm.expectRevert(bytes("MinerRegistryFacet: not found"));
        MinerLifecycleFacet(diamond).reregisterMiner(id + 5, "ipfs://r", bytes32(uint256(9)), mallory, 10_000, _intents(1));
        // The field checks still apply.
        vm.prank(a);
        vm.expectRevert(bytes("MinerRegistryFacet: zero fee address"));
        MinerLifecycleFacet(diamond).reregisterMiner(id, "ipfs://r", bytes32(uint256(9)), address(0), 10_000, _intents(1));
    }

    function test_reregister_waitsForTheMigrationLikeRegister() public {
        uint256 id = _reg(a, 1);
        _dereg(a, id);
        _reopenMigration();
        vm.prank(a);
        vm.expectRevert(bytes("registration opens when the migration closes"));
        MinerLifecycleFacet(diamond).reregisterMiner(id, "ipfs://r", bytes32(uint256(9)), a, 10_000, _intents(1));
    }

    function test_reregisterFor_ownersSignatureNonceExpiryAndMaxBond() public {
        uint256 id = _reg(a, 1);
        _dereg(a, id);
        bytes32 yaml = bytes32(uint256(4242));
        uint256 deadline = block.timestamp + 1 hours;
        // Wrong key for a.
        _expectReregForRevert(a, id, yaml, deadline, KEY_B, 0, "LibMetaTx: bad signature");
        // b signs for itself: not b's id.
        _expectReregForRevert(b, id, yaml, deadline, KEY_B, 0, "MinerRegistryFacet: not the registrant");
        // Expired.
        vm.warp(deadline + 1);
        _expectReregForRevert(a, id, yaml, deadline, KEY_A, 0, "LibMetaTx: signature expired");
        deadline = vm.getBlockTimestamp() + 1 hours; // via-IR caches block.timestamp
        // Above the signed maxBond.
        (, uint256 want) = MinerRegistryFacet(diamond).quoteMinerBond(2);
        sigMaxBond = want - 1;
        _expectReregForRevert(a, id, yaml, deadline, KEY_A, 2, "bond above maxBond");
        sigMaxBond = want;

        bytes memory sig = _sign(KEY_A, _onIdDigest(REREG_TYPEHASH, a, id, yaml, 2, 2, deadline));
        uint256 relayerBefore = usdc.balanceOf(relayer);
        uint256 before = usdc.balanceOf(a);
        _reregFor(a, id, yaml, 2, deadline, sig);
        assertTrue(_active(id));
        assertEq(before - usdc.balanceOf(a), want, "the owner paid the bond");
        assertEq(usdc.balanceOf(relayer), relayerBefore, "the relayer paid nothing");
        // Replay after another ending: the nonce moved on.
        _dereg(a, id);
        vm.roll(block.number + 1);
        vm.prank(relayer);
        vm.expectRevert(bytes("LibMetaTx: bad signature"));
        MinerLifecycleFacet(diamond).reregisterMinerFor(a, id, "ipfs://r", yaml, a, 30_000, _intents(2), sigMaxBond, deadline, sig);
    }

    /// An UpdateMiner signature is not a ReregisterMiner one (own type hash).
    function test_reregisterFor_refusesAnUpdateSignature() public {
        uint256 id = _reg(a, 1);
        _dereg(a, id);
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _sign(KEY_A, _onIdDigest(UPDATE_TYPEHASH, a, id, bytes32(uint256(1)), 1, 0, deadline));
        vm.prank(relayer);
        vm.expectRevert(bytes("LibMetaTx: bad signature"));
        MinerLifecycleFacet(diamond).reregisterMinerFor(a, id, "ipfs://r", bytes32(uint256(1)), a, 30_000, _intents(1), sigMaxBond, deadline, sig);
    }

    function _expectReregForRevert(
        address who,
        uint256 id,
        bytes32 yaml,
        uint256 deadline,
        uint256 key,
        uint256 nonce,
        bytes memory reason
    ) internal {
        bytes memory sig = _sign(key, _onIdDigest(REREG_TYPEHASH, who, id, yaml, 2, nonce, deadline));
        vm.prank(relayer);
        vm.expectRevert(reason);
        MinerLifecycleFacet(diamond).reregisterMinerFor(who, id, "ipfs://r", yaml, who, 30_000, _intents(2), sigMaxBond, deadline, sig);
    }

    // ── Transfer: offer / accept, ended ids only ─────────────────────────────

    function test_transfer_toAnotherWallet() public {
        uint256 id = _reg(a, 1);
        _dereg(a, id);
        vm.expectEmit(true, true, true, true, diamond);
        emit MinerTransferOffered(id, a, b);
        _offer(a, id, b);
        assertEq(MinerLifecycleFacet(diamond).minerOffer(id), b);
        assertEq(_owner(id), a, "nothing moves before the accept");
        vm.expectEmit(true, true, true, true, diamond);
        emit MinerTransferred(id, a, b);
        _accept(b, id);
        assertEq(_owner(id), b);
        assertEq(MinerLifecycleFacet(diamond).minerOffer(id), address(0), "offer used up");
        assertFalse(_active(id), "still ended until the new owner re-registers");
        _rereg(b, id, 1);
        assertTrue(_active(id));
        (,,,,, address fee,,) = MinerRegistryFacet(diamond).getMiner(id);
        assertEq(fee, b);
    }

    /// The owner's own other wallet: the same two steps, signed by each wallet.
    function test_transfer_toOwnOtherWallet() public {
        address cold = vm.addr(0xC01D);
        _fund(cold);
        uint256 id = _reg(a, 2);
        _dereg(a, id);
        _offer(a, id, cold);
        _accept(cold, id);
        _rereg(cold, id, 2);
        assertEq(_owner(id), cold);
        assertTrue(_active(id));
    }

    function test_offer_onlyTheOwnerOfAnEndedId() public {
        uint256 id = _reg(a, 1);
        vm.prank(a);
        vm.expectRevert(bytes("MinerRegistryFacet: still active"));
        MinerLifecycleFacet(diamond).offerMiner(id, b);
        _dereg(a, id);
        vm.prank(mallory);
        vm.expectRevert(bytes("MinerRegistryFacet: not the registrant"));
        MinerLifecycleFacet(diamond).offerMiner(id, mallory);
        vm.prank(mallory);
        vm.expectRevert(bytes("MinerRegistryFacet: not found"));
        MinerLifecycleFacet(diamond).offerMiner(id + 9, mallory);
        vm.prank(a);
        vm.expectRevert(bytes("MinerRegistryFacet: offer to self"));
        MinerLifecycleFacet(diamond).offerMiner(id, a);
    }

    function test_accept_onlyTheNamedRecipient() public {
        uint256 id = _reg(a, 1);
        _dereg(a, id);
        vm.prank(b);
        vm.expectRevert(bytes("MinerRegistryFacet: no offer"));
        MinerLifecycleFacet(diamond).acceptMiner(id); // no offer yet
        _offer(a, id, b);
        vm.prank(mallory);
        vm.expectRevert(bytes("MinerRegistryFacet: no offer"));
        MinerLifecycleFacet(diamond).acceptMiner(id);
        vm.prank(a);
        vm.expectRevert(bytes("MinerRegistryFacet: no offer"));
        MinerLifecycleFacet(diamond).acceptMiner(id);
        assertEq(_owner(id), a);
    }

    function test_offer_cancelWithZero() public {
        uint256 id = _reg(a, 1);
        _dereg(a, id);
        _offer(a, id, b);
        vm.expectEmit(true, true, true, true, diamond);
        emit MinerTransferOffered(id, a, address(0));
        _offer(a, id, address(0));
        vm.prank(b);
        vm.expectRevert(bytes("MinerRegistryFacet: no offer"));
        MinerLifecycleFacet(diamond).acceptMiner(id);
    }

    function test_offer_aNewOfferKillsTheOldOne() public {
        uint256 id = _reg(a, 1);
        _dereg(a, id);
        _offer(a, id, mallory);
        _offer(a, id, b);
        vm.prank(mallory);
        vm.expectRevert(bytes("MinerRegistryFacet: no offer"));
        MinerLifecycleFacet(diamond).acceptMiner(id);
        _accept(b, id);
        assertEq(_owner(id), b);
    }

    function test_offer_usedOnceAndNotReplayable() public {
        uint256 id = _transferEnded(1);
        vm.prank(b);
        vm.expectRevert(bytes("MinerRegistryFacet: no offer"));
        MinerLifecycleFacet(diamond).acceptMiner(id);
        vm.prank(a);
        vm.expectRevert(bytes("MinerRegistryFacet: no offer"));
        MinerLifecycleFacet(diamond).acceptMiner(id);
        // b can pass it on; a gets it back only if b offers it.
        _offer(b, id, a);
        _accept(a, id);
        assertEq(_owner(id), a);
    }

    /// An offer dies when the owner re-registers: ending the id again later
    /// does not wake it up.
    function test_offer_clearedByReregister() public {
        uint256 id = _reg(a, 1);
        _dereg(a, id);
        _offer(a, id, b);
        _rereg(a, id, 1);
        assertEq(MinerLifecycleFacet(diamond).minerOffer(id), address(0));
        _dereg(a, id);
        vm.prank(b);
        vm.expectRevert(bytes("MinerRegistryFacet: no offer"));
        MinerLifecycleFacet(diamond).acceptMiner(id);
        assertEq(_owner(id), a);
    }

    /// After the transfer the old owner has no power over the id.
    function test_transfer_oldOwnerKeepsNoPowers() public {
        uint256 id = _transferEnded(1);
        vm.startPrank(a);
        vm.expectRevert(bytes("MinerRegistryFacet: not the registrant"));
        MinerLifecycleFacet(diamond).reregisterMiner(id, "ipfs://r", bytes32(uint256(70)), a, 10_000, _intents(1));
        vm.expectRevert(bytes("MinerRegistryFacet: not the registrant"));
        MinerLifecycleFacet(diamond).offerMiner(id, a);
        vm.expectRevert("only the miner's registrant");
        SettlementFacet(diamond).setMinerPayoutAddress(bytes32(id), a);
        vm.stopPrank();

        _rereg(b, id, 1);
        vm.startPrank(a);
        vm.expectRevert(bytes("MinerRegistryFacet: not the registrant"));
        MinerRegistryFacet(diamond).updateMiner(id, "ipfs://x", bytes32(uint256(71)), a, 10_000, _intents(1));
        vm.expectRevert(bytes("MinerRegistryFacet: not the registrant"));
        MinerRegistryFacet(diamond).deregisterMiner(id);
        vm.expectRevert(bytes("MinerRegistryFacet: not the owner"));
        MinerRegistryFacet(diamond).requalifyMiner(id, "INTENT_0");
        vm.stopPrank();

        // The new owner has them all.
        vm.prank(b);
        MinerRegistryFacet(diamond).requalifyMiner(id, "INTENT_0");
        vm.prank(b);
        SettlementFacet(diamond).setMinerPayoutAddress(bytes32(id), address(0xFEE));
        assertEq(_upd(b, id, 2), id);
        _dereg(b, id);
    }

    /// From the accept the id pays the new owner (minerPayout is what
    /// claimMinerEntitlement pays): never the old redirect or old feeAddress,
    /// which may be a wallet the seller lost.
    function test_transfer_paysTheNewOwnerFromTheAccept() public {
        uint256 id = _reg(a, 1);
        vm.prank(a);
        SettlementFacet(diamond).setMinerPayoutAddress(bytes32(id), address(0xA77));
        _dereg(a, id);
        _offer(a, id, b);
        assertEq(SettlementFacet(diamond).minerPayout(id), address(0xA77), "a's until the accept");
        _accept(b, id);
        assertEq(SettlementFacet(diamond).getMinerPayoutAddress(bytes32(id)), address(0));
        (,,,,, address fee,,) = MinerRegistryFacet(diamond).getMiner(id);
        assertEq(fee, b);
        assertEq(SettlementFacet(diamond).minerPayout(id), b);
        _rereg(b, id, 1);
        assertEq(SettlementFacet(diamond).minerPayout(id), b);
    }

    /// A redirect is per id, so it outlives an in-place update.
    function test_update_payoutRedirectStillWins() public {
        uint256 id = _reg(a, 1);
        vm.prank(a);
        SettlementFacet(diamond).setMinerPayoutAddress(bytes32(id), address(0xA77));
        vm.prank(a);
        MinerRegistryFacet(diamond).updateMiner(id, "ipfs://u", bytes32(uint256(55)), address(0xFEE), 10_000, _intents(1));
        assertEq(SettlementFacet(diamond).minerPayout(id), address(0xA77));
        vm.prank(a);
        SettlementFacet(diamond).setMinerPayoutAddress(bytes32(id), address(0));
        assertEq(SettlementFacet(diamond).minerPayout(id), address(0xFEE));
    }

    /// Old signatures by the seller are dead after the transfer.
    function test_transfer_oldOwnerSignaturesAreDead() public {
        uint256 id = _transferEnded(1);
        uint256 deadline = block.timestamp + 1 hours;
        _expectReregForRevert(a, id, bytes32(uint256(8)), deadline, KEY_A, 2, "MinerRegistryFacet: not the registrant");
        _rereg(b, id, 1);
        bytes memory sig = _sign(KEY_A, _onIdDigest(UPDATE_TYPEHASH, a, id, bytes32(uint256(9)), 2, 2, deadline));
        vm.prank(relayer);
        vm.expectRevert(bytes("MinerRegistryFacet: not the registrant"));
        MinerRegistryFacet(diamond).updateMinerFor(a, id, "ipfs://r", bytes32(uint256(9)), a, 30_000, _intents(2), sigMaxBond, deadline, sig);
    }

    /// A relayed signature held back cannot roll back a later direct update.
    function test_staleUpdateSignatureDiesOnADirectUpdate() public {
        uint256 id = _reg(a, 1);
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 yaml = bytes32(uint256(600));
        bytes memory held = _sign(KEY_A, _onIdDigest(UPDATE_TYPEHASH, a, id, yaml, 2, 1, deadline));
        _upd(a, id, 3);
        vm.roll(block.number + 1);
        vm.prank(relayer);
        vm.expectRevert(bytes("LibMetaTx: bad signature"));
        MinerRegistryFacet(diamond).updateMinerFor(a, id, "ipfs://r", yaml, a, 30_000, _intents(2), sigMaxBond, deadline, held);
    }

    /// A DeregisterMiner signature held back dies when the id is re-registered.
    function test_staleDeregisterSignatureDiesOnReregister() public {
        uint256 id = _reg(a, 1);
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 h = keccak256(
            abi.encode(
                keccak256("DeregisterMiner(address miner,uint256 registrationId,uint256 nonce,uint256 deadline)"),
                a, id, uint256(1), deadline
            )
        );
        bytes memory held = _sign(KEY_A, h);
        _dereg(a, id);
        _rereg(a, id, 1);
        vm.prank(relayer);
        vm.expectRevert(bytes("LibMetaTx: bad signature"));
        MinerRegistryFacet(diamond).deregisterMinerFor(a, id, deadline, held);
        assertTrue(_active(id));
    }

    /// Long strings (over 31 bytes, stored out of line) are rewritten in place
    /// with nothing of the old record left.
    function test_update_longStringsRewrittenInPlace() public {
        string[] memory longOnes = new string[](3);
        longOnes[0] = "A_VERY_LONG_INTENT_NAME_THAT_IS_OVER_THIRTY_TWO_BYTES_0";
        longOnes[1] = "A_VERY_LONG_INTENT_NAME_THAT_IS_OVER_THIRTY_TWO_BYTES_1";
        longOnes[2] = "A_VERY_LONG_INTENT_NAME_THAT_IS_OVER_THIRTY_TWO_BYTES_2";
        vm.prank(a);
        uint256 id = MinerRegistryFacet(diamond).registerMiner(
            "https://example.com/a/very/long/path/to/the/first/miner.yaml", bytes32(uint256(1)), a, 10_000, longOnes
        );
        string[] memory next = new string[](1);
        next[0] = "SHORT";
        vm.prank(a);
        MinerRegistryFacet(diamond).updateMiner(id, "ipfs://s", bytes32(uint256(2)), a, 10_000, next);
        (, string memory url,,,,,, string[] memory s) = MinerRegistryFacet(diamond).getMiner(id);
        assertEq(url, "ipfs://s");
        assertEq(s.length, 1);
        assertEq(s[0], "SHORT");
        // Growing back reads the new values, not leftovers.
        string[] memory two = new string[](2);
        (two[0], two[1]) = ("B0", "B1");
        vm.prank(a);
        MinerRegistryFacet(diamond).updateMiner(id, "ipfs://t", bytes32(uint256(3)), a, 10_000, two);
        (,,,,,,, s) = MinerRegistryFacet(diamond).getMiner(id);
        assertEq(s.length, 2);
        assertEq(s[0], "B0");
        assertEq(s[1], "B1");
    }

    /// Bonds stay with the wallet that posted them: a keeps its released bond,
    /// b posts its own, and each wallet withdraws only its own.
    function test_transfer_bondsStayWithTheirWallets() public {
        uint256 id = _reg(a, 2);
        (,, uint256 heldA) = MinerRegistryFacet(diamond).minerBondOf(a);
        _dereg(a, id);
        _offer(a, id, b);
        _accept(b, id);
        (uint256 relA,) = MinerRegistryFacet(diamond).releasedMinerBond(a);
        assertEq(relA, heldA, "a's bond released to a");
        (uint256 relB,) = MinerRegistryFacet(diamond).releasedMinerBond(b);
        assertEq(relB, 0);
        (uint256 bUsd,) = MinerRegistryFacet(diamond).minerBond(id);
        assertEq(bUsd, 0, "an ended id carries no bond");

        uint256 bBefore = usdc.balanceOf(b);
        _rereg(b, id, 2);
        (uint256 intentsB,, uint256 heldB) = MinerRegistryFacet(diamond).minerBondOf(b);
        assertEq(intentsB, 2);
        assertEq(bBefore - usdc.balanceOf(b), heldB, "b posted its own bond");
        (uint256 intentsA,,) = MinerRegistryFacet(diamond).minerBondOf(a);
        assertEq(intentsA, 0);

        vm.prank(b);
        vm.expectRevert(bytes("no released bond"));
        MinerRegistryFacet(diamond).withdrawMinerBond();
        uint256 aBefore = usdc.balanceOf(a);
        vm.prank(a);
        MinerRegistryFacet(diamond).withdrawMinerBond();
        assertEq(usdc.balanceOf(a) - aBefore, heldA);

        _dereg(b, id);
        (relB,) = MinerRegistryFacet(diamond).releasedMinerBond(b);
        assertEq(relB, heldB, "b's bond released to b");
    }

    // ── Ids: counter only, never reused, never taken ─────────────────────────

    function test_ids_counterOnlyNeverReused() public {
        uint256 id = _reg(a, 1);
        _upd(a, id, 2);
        _dereg(a, id);
        _rereg(a, id, 1);
        _dereg(a, id);
        _offer(a, id, b);
        _accept(b, id);
        _rereg(b, id, 1);
        assertEq(MinerRegistryFacet(diamond).minerCount(), id, "nothing above issued");
        assertEq(_reg(mallory, 1), id + 1, "the next id is the counter's");
    }

    /// A deregistered id stays its owner's: another wallet gets a new id and
    /// cannot re-register, offer or accept the old one.
    function test_ids_endedIdCannotBeTakenByAnyoneElse() public {
        uint256 id = _reg(a, 1);
        _dereg(a, id);
        vm.startPrank(mallory);
        vm.expectRevert(bytes("MinerRegistryFacet: not the registrant"));
        MinerLifecycleFacet(diamond).reregisterMiner(id, "ipfs://m", bytes32(uint256(1)), mallory, 10_000, _intents(1));
        vm.expectRevert(bytes("MinerRegistryFacet: not the registrant"));
        MinerLifecycleFacet(diamond).offerMiner(id, mallory);
        vm.expectRevert(bytes("MinerRegistryFacet: no offer"));
        MinerLifecycleFacet(diamond).acceptMiner(id);
        vm.expectRevert(bytes("MinerRegistryFacet: not the registrant"));
        MinerRegistryFacet(diamond).updateMiner(id, "ipfs://m", bytes32(uint256(1)), mallory, 10_000, _intents(1));
        vm.stopPrank();
        // Same YAML as a's: a new id.
        vm.prank(mallory);
        uint256 got = MinerRegistryFacet(diamond).registerMiner("ipfs://m", bytes32(uint256(1)), mallory, 10_000, _intents(1));
        assertEq(got, id + 1);
        assertEq(_owner(id), a);
    }

    /// importMiners cannot land on an issued id, and is closed for good after closeMigration.
    function test_ids_importCannotLandOnAnIssuedId() public {
        _reg(a, 1);
        uint256 issued = _reg(a, 1);
        _reopenMigration(); // as before closeMigration, to reach importMiners
        usdc.mint(address(this), 100e6);
        usdc.approve(diamond, type(uint256).max);
        LibMigrationOps.MinerImport[] memory batch = new LibMigrationOps.MinerImport[](1);
        batch[0] = LibMigrationOps.MinerImport({
            registrationId: issued,
            miner: mallory,
            yamlUrl: "ipfs://i",
            yamlHash: bytes32(uint256(31)),
            feeAddress: mallory,
            minPriceUsdc: 10_000,
            supportedIntents: _intents(1)
        });
        vm.expectRevert(bytes("MinerRegistryFacet: id taken"));
        MinerRegistryFacet(diamond).importMiners(batch);
        batch[0].registrationId = issued - 1;
        vm.expectRevert(bytes("MinerRegistryFacet: id taken"));
        MinerRegistryFacet(diamond).importMiners(batch);
        vm.prank(mallory);
        vm.expectRevert(); // admin only
        MinerRegistryFacet(diamond).importMiners(batch);
        MinerRegistryFacet(diamond).closeMigration();
        batch[0].registrationId = issued + 10;
        vm.expectRevert();
        MinerRegistryFacet(diamond).importMiners(batch);
    }

    /// GHSA-8gcw: the intentId index follows the record, so the old key is freed and no longer resolves.
    function test_intentIdIndexFollowsTheRecord() public {
        bytes4[] memory sel = new bytes4[](1);
        sel[0] = IntentRegistryFacet.getEntitiesForIntent.selector;
        IDiamondCut.FacetCut[] memory cut = new IDiamondCut.FacetCut[](1);
        cut[0] = IDiamondCut.FacetCut(address(new IntentRegistryFacet()), IDiamondCut.FacetCutAction.Add, sel);
        IDiamondCut(diamond).diamondCut(cut, address(0), "");

        bytes32 h = bytes32(uint256(7));
        vm.startPrank(a);
        uint256 id = MinerRegistryFacet(diamond).registerMiner("ipfs://m", h, a, 10_000, _intents(1));
        MinerRegistryFacet(diamond).updateMiner(id, "ipfs://m", h, a, 10_000, _intents(1)); // same block, same hash
        MinerRegistryFacet(diamond).deregisterMiner(id);
        MinerLifecycleFacet(diamond).reregisterMiner(id, "ipfs://m", h, a, 10_000, _intents(1));
        (,,,, bytes32 first,,,) = MinerRegistryFacet(diamond).getMiner(id);
        MinerRegistryFacet(diamond).updateMiner(id, "ipfs://u", bytes32(uint256(8)), a, 10_000, _intents(1));
        vm.stopPrank();
        (uint256[] memory stale,) = IntentRegistryFacet(diamond).getEntitiesForIntent(first);
        assertEq(stale.length, 0, "old intentId no longer resolves");
        (,,,, bytes32 cur,,,) = MinerRegistryFacet(diamond).getMiner(id);
        (uint256[] memory live,) = IntentRegistryFacet(diamond).getEntitiesForIntent(cur);
        assertEq(live.length, 1);
        assertEq(live[0], id);
        _dereg(a, id);
        (live,) = IntentRegistryFacet(diamond).getEntitiesForIntent(cur);
        assertEq(live.length, 0, "an ended id does not resolve");
    }
}
