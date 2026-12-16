// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";
import "./LedgerTree.sol";
import "../evm/facets/EscrowBondFacet.sol";
import "../evm/facets/LedgerChallengeFacet.sol";
import "../evm/libraries/LibEscrowBond.sol";
import "@openzeppelin/contracts/utils/Strings.sol";

/// A USDC whose transfer can call back into the diamond, to prove the lock.
contract ReentrantUSDC {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint8 public constant decimals = 6;
    address internal target;
    bytes internal hook;

    function arm(address t, bytes calldata data) external {
        (target, hook) = (t, data);
    }

    function mint(address to, uint256 a) external {
        balanceOf[to] += a;
    }

    function approve(address s, uint256 a) external returns (bool) {
        allowance[msg.sender][s] = a;
        return true;
    }

    function transfer(address to, uint256 a) external returns (bool) {
        _move(msg.sender, to, a);
        if (target != address(0)) {
            address t = target;
            target = address(0);
            (bool ok, bytes memory ret) = t.call(hook);
            if (!ok) {
                assembly {
                    revert(add(ret, 32), mload(ret))
                }
            }
        }
        return true;
    }

    function transferFrom(address f, address to, uint256 a) external returns (bool) {
        allowance[f][msg.sender] -= a;
        _move(f, to, a);
        return true;
    }

    function _move(address f, address to, uint256 a) internal {
        balanceOf[f] -= a;
        balanceOf[to] += a;
    }
}

/// An ERC-1271 wallet that accepts its signer's signatures.
contract Wallet1271 {
    address internal immutable signer;

    constructor(address s) {
        signer = s;
    }

    function isValidSignature(bytes32 h, bytes calldata sig) external view returns (bytes4) {
        (address a,,) = ECDSA.tryRecoverCalldata(h, sig);
        return a == signer ? bytes4(0x1626ba7e) : bytes4(0xffffffff);
    }
}

/// EscrowBondFacet on a real diamond: every check, the six calls, and that a
/// bond debit can never make a live root challengeable (DESIGN §A.2, §A.9).
contract EscrowBondTest is FlywheelFixture {
    EscrowBondFacet internal B;
    LedgerFacet internal L;

    uint256 internal constant OWNER_KEY = 0xA11CE5;
    uint256 internal constant ATTESTER_KEY = 0xA77E57;
    address internal owner_;
    address internal attester;
    address internal registrant = address(0x5111);

    string internal constant PREFIX = "BOND_TEST";
    uint256 internal epoch;
    uint256 internal yamlNonce;
    mapping(uint64 => LedgerTree.Leaf[]) internal leavesOf;

    event EscrowBondPaid(
        address indexed owner, address indexed registrant, uint256 amount, uint256 nonce, bytes4 selector
    );
    event BondAttesterSet(address indexed attester);

    function setUp() public override {
        super.setUp();
        owner_ = vm.addr(OWNER_KEY);
        attester = vm.addr(ATTESTER_KEY);
        L = LedgerFacet(diamond);
        B = EscrowBondFacet(diamond);
        _cutMinerRegistry();
        _cutIntentRegistry();
        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](2);
        cuts[0] = IDiamondCut.FacetCut(
            address(new EscrowBondFacet()), IDiamondCut.FacetCutAction.Add, FacetSelectors.getEscrowBondSelectors()
        );
        cuts[1] = IDiamondCut.FacetCut(
            address(new LedgerChallengeFacet()),
            IDiamondCut.FacetCutAction.Add,
            FacetSelectors.getLedgerChallengeSelectors()
        );
        IDiamondCut(diamond).diamondCut(cuts, address(0), "");
        MinerRegistryFacet(diamond).addPrefix(PREFIX, 3);
        _setGenesisBond();
        IntentRegistryFacet(diamond).setEntityBonds(100_000, 1_000_000);
        IntentCatalogFacet(diamond).setRegisterIntentUsd(1_000_000);
        IntentCatalogFacet(diamond).setIntentProposalParams(1_000_000, false);
        B.setBondAttester(attester);
        vm.prank(registrant);
        usdc.approve(diamond, type(uint256).max);
    }

    // ── Helpers ──────────────────────────────────────────────────────────────

    function _now() internal view returns (uint256) {
        return vm.getBlockTimestamp();
    }

    function _fund(address who, uint256 amount) internal {
        usdc.mint(who, amount);
        vm.startPrank(who);
        usdc.approve(diamond, amount);
        L.depositUSDC(amount);
        vm.stopPrank();
    }

    /// A miner bond of exactly `usd` for one intent.
    function _minerBond(uint256 usd) internal {
        MinerRegistryFacet(diamond)
            .setMinerBondParams(
                LibMinerBond.Params({
                baseUsd: uint64(usd), additionalUsd: 0, bulkUsd: 0, fullPriceIntents: 1, releaseDelay: 0
            })
            );
    }

    function _intents(uint256 n) internal pure returns (string[] memory s) {
        s = new string[](n);
        for (uint256 i = 0; i < n; i++) {
            s[i] = string.concat("INTENT_", Strings.toString(i));
        }
    }

    function _registerCall() internal returns (bytes memory) {
        return abi.encodeCall(
            MinerRegistryFacet.registerMiner, ("ipfs://m", bytes32(++yamlNonce), registrant, 10_000, _intents(1))
        );
    }

    function _leaf(address a, uint256 c) internal pure returns (LedgerTree.Leaf[] memory ls) {
        ls = new LedgerTree.Leaf[](1);
        ls[0] = LedgerTree.Leaf(a, uint64(c), 0);
    }

    function _none() internal pure returns (LedgerTree.Leaf[] memory) {}

    /// Submits a root of `ls` (sorted) cut off now; at delay 0 it activates at once.
    function _submit(LedgerTree.Leaf[] memory ls, uint256 booked) internal returns (uint64 seq) {
        LibLedger.Header memory h = LedgerTree.header(LedgerTree.build(ls), ls.length, booked, _now());
        vm.prank(keeper);
        SettlementFacet(diamond).submitEpoch(++epoch, LibEntitlement.protocolStateRoot(_emptyRoots()), hex"", 0, 0, h);
        seq = uint64(SettlementFacet(diamond).stateSequence());
        for (uint256 i = 0; i < ls.length; i++) {
            leavesOf[seq].push(ls[i]);
        }
    }

    function _submit(LedgerTree.Leaf[] memory ls) internal returns (uint64) {
        return _submit(ls, 0);
    }

    function _proofIn(uint64 seq, address who) internal view returns (LibLedger.LeafProof[] memory) {
        LedgerTree.Leaf[] memory ls = leavesOf[seq];
        if (seq == 0 || ls.length == 0) return new LibLedger.LeafProof[](0);
        return LedgerTree.proofOf(LedgerTree.build(ls), ls, who);
    }

    /// The active root's proof, then one per non-vetoed pending root: the node's builder.
    function _proofs(address who) internal view returns (uint64 active, LibLedger.LeafProof[][] memory ps) {
        active = L.activeLedgerRoot().seq;
        uint256 latest = SettlementFacet(diamond).stateSequence();
        uint64[] memory live = new uint64[](16);
        uint256 n;
        for (uint256 s = active + 1; s <= latest; s++) {
            (bool inRing, bool vetoed,,,) = L.ledgerRootState(uint64(s));
            if (inRing && !vetoed) live[n++] = uint64(s);
        }
        ps = new LibLedger.LeafProof[][](n + 1);
        ps[0] = _proofIn(active, who);
        for (uint256 i = 0; i < n; i++) {
            ps[i + 1] = _proofIn(live[i], who);
        }
    }

    function _payment(uint256 amount, bytes memory call) internal view returns (LibEscrowBond.BondFromEscrow memory) {
        return
            LibEscrowBond.BondFromEscrow(owner_, registrant, amount, keccak256(call), B.bondNonce(owner_), _now() + 600);
    }

    function _sign(uint256 key, bytes32 d) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, d);
        return abi.encodePacked(r, s, v);
    }

    function _sigs(LibEscrowBond.BondFromEscrow memory p) internal view returns (bytes memory os, bytes memory as_) {
        (bytes32 od, bytes32 ad) = B.bondFromEscrowDigests(p);
        return (_sign(OWNER_KEY, od), _sign(ATTESTER_KEY, ad));
    }

    function _send(LibEscrowBond.BondFromEscrow memory p, bytes memory os, bytes memory as_, bytes memory call)
        internal
        returns (bytes memory)
    {
        (uint64 a, LibLedger.LeafProof[][] memory ps) = _proofs(p.owner);
        vm.prank(registrant);
        return B.payBondFromEscrow(p, os, as_, a, ps, call);
    }

    function _expectSendRevert(
        LibEscrowBond.BondFromEscrow memory p,
        bytes memory os,
        bytes memory as_,
        bytes memory call,
        bytes memory reason
    ) internal {
        (uint64 a, LibLedger.LeafProof[][] memory ps) = _proofs(p.owner);
        vm.prank(registrant);
        vm.expectRevert(reason);
        B.payBondFromEscrow(p, os, as_, a, ps, call);
    }

    /// Signs and sends `call` paying `amount`.
    function _pay(uint256 amount, bytes memory call) internal returns (bytes memory) {
        LibEscrowBond.BondFromEscrow memory p = _payment(amount, call);
        (bytes memory os, bytes memory as_) = _sigs(p);
        return _send(p, os, as_, call);
    }

    function _expectPayRevert(uint256 amount, bytes memory call, bytes memory reason) internal {
        LibEscrowBond.BondFromEscrow memory p = _payment(amount, call);
        (bytes memory os, bytes memory as_) = _sigs(p);
        _expectSendRevert(p, os, as_, call, reason);
    }

    function _bondUsdc(address miner) internal view returns (uint256 usdc_) {
        (,, usdc_) = MinerRegistryFacet(diamond).minerBondOf(miner);
    }

    function _withdrawn(address a) internal view returns (uint256 w) {
        (, w,,) = L.ledgerAccount(a);
    }

    function _liability() internal view returns (uint256 e) {
        (,,, e,) = L.ledgerTotals();
    }

    /// 10 USDC deposited, an active root charging 2.
    function _standard() internal {
        _fund(owner_, 10e6);
        _submit(_leaf(owner_, 2e6));
    }

    // ── The happy paths ──────────────────────────────────────────────────────

    /// The embedded wallet's escrow pays the smart wallet's registration.
    function test_pay_registerMiner_ownerSignsForTheRegistrant() public {
        _standard();
        uint256 obligations = TreasuryFacet(diamond).obligations(address(usdc));
        uint256 liability = _liability();
        bytes memory call = _registerCall();
        vm.expectEmit(true, true, false, true, diamond);
        emit EscrowBondPaid(owner_, registrant, 1e6, 0, MinerRegistryFacet.registerMiner.selector);
        bytes memory ret = _pay(1e6, call);
        uint256 id = abi.decode(ret, (uint256));
        (address miner,,,,,,,) = MinerRegistryFacet(diamond).getMiner(id);
        assertEq(miner, registrant, "the registrant owns the registration");
        assertEq(_bondUsdc(registrant), 1e6);
        assertEq(_withdrawn(owner_), 1e6);
        assertEq(B.bondNonce(owner_), 1);
        assertEq(usdc.balanceOf(registrant), 0, "the hop leaves nothing behind");
        assertEq(_liability(), liability - 1e6);
        assertEq(TreasuryFacet(diamond).obligations(address(usdc)), obligations, "escrow moved into the bond");
        (, uint256 tw,,,) = L.ledgerTotals();
        assertEq(tw, 1e6);
    }

    function test_pay_ownerSendsItWithNoSignature() public {
        _standard();
        bytes memory call = abi.encodeCall(
            MinerRegistryFacet.registerMiner, ("ipfs://m", bytes32(++yamlNonce), owner_, 10_000, _intents(1))
        );
        LibEscrowBond.BondFromEscrow memory p =
            LibEscrowBond.BondFromEscrow(owner_, owner_, 1e6, keccak256(call), 0, _now() + 600);
        (, bytes32 ad) = B.bondFromEscrowDigests(p);
        vm.prank(owner_);
        usdc.approve(diamond, 1e6);
        (uint64 a, LibLedger.LeafProof[][] memory ps) = _proofs(owner_);
        vm.prank(owner_);
        B.payBondFromEscrow(p, "", _sign(ATTESTER_KEY, ad), a, ps, call);
        assertEq(_bondUsdc(owner_), 1e6);
        assertEq(_withdrawn(owner_), 1e6);
    }

    /// updateMiner pays only the growth: 2 intents after 1 = $0.10.
    function test_pay_updateMinerGrowth() public {
        _standard();
        usdc.mint(registrant, 1e6);
        _openRegistration();
        vm.prank(registrant);
        uint256 id = MinerRegistryFacet(diamond)
            .registerMiner("ipfs://m", bytes32(++yamlNonce), registrant, 10_000, _intents(1));
        bytes memory call = abi.encodeCall(
            MinerRegistryFacet.updateMiner, (id, "ipfs://m", bytes32(++yamlNonce), registrant, 10_000, _intents(2))
        );
        _pay(100_000, call);
        assertEq(_bondUsdc(registrant), 1_100_000);
        assertEq(_withdrawn(owner_), 100_000);
    }

    function test_pay_registerWasm() public {
        _standard();
        bytes memory call = abi.encodeCall(
            IntentRegistryFacet.registerWasm,
            (keccak256("wasm"), "ipfs://w", PREFIX, registrant, "https://run.example/w")
        );
        uint256 id = abi.decode(_pay(100_000, call), (uint256));
        (,,,,,, uint256 bond,,) = IntentRegistryFacet(diamond).getWasm(id);
        assertEq(bond, 100_000);
    }

    function test_pay_bondContributor() public {
        _standard();
        _pay(1e6, abi.encodeCall(IntentRegistryFacet.bondContributor, ()));
        assertEq(IntentRegistryFacet(diamond).contributorBond(registrant), 1e6);
    }

    function test_pay_registerIntent() public {
        _standard();
        LibIntentCatalog.Spec memory none;
        _pay(1e6, abi.encodeCall(IntentCatalogFacet.registerIntent, ("BOND_TEST_PARIS", "Weather in Paris.", none)));
        (address creator,) = IntentCatalogFacet(diamond).getIntentCreator("BOND_TEST_PARIS");
        assertEq(creator, registrant);
    }

    function test_pay_proposeIntent() public {
        _standard();
        LibIntentCatalog.Spec memory none;
        _pay(1e6, abi.encodeCall(IntentCatalogFacet.proposeIntent, ("BOND_TEST_LAHORE", "Weather in Lahore.", none)));
        assertEq(_withdrawn(owner_), 1e6);
    }

    /// No root has activated yet: the bound is deposited − withdrawn − pending charges.
    function test_pay_beforeAnyRoot() public {
        _fund(owner_, 1e6);
        _pay(1e6, _registerCall());
        assertEq(_withdrawn(owner_), 1e6);
    }

    /// A contract owner signs with ERC-1271.
    function test_pay_erc1271Owner() public {
        Wallet1271 w = new Wallet1271(vm.addr(0xB0B5));
        _fund(address(w), 10e6);
        _submit(_none());
        bytes memory call = _registerCall();
        LibEscrowBond.BondFromEscrow memory p =
            LibEscrowBond.BondFromEscrow(address(w), registrant, 1e6, keccak256(call), 0, _now() + 600);
        (bytes32 od, bytes32 ad) = B.bondFromEscrowDigests(p);
        _expectSendRevert(p, _sign(OWNER_KEY, od), _sign(ATTESTER_KEY, ad), call, "bond: bad owner signature");
        _send(p, _sign(0xB0B5, od), _sign(ATTESTER_KEY, ad), call);
        assertEq(_withdrawn(address(w)), 1e6);
    }

    /// An EIP-7702 account has code but signs as an EOA.
    function test_pay_eoaWithCodeSignsAsAnEoa() public {
        _standard();
        vm.etch(owner_, abi.encodePacked(hex"ef0100", address(0xAA)));
        _pay(1e6, _registerCall());
        assertEq(_withdrawn(owner_), 1e6);
    }

    // ── The checks, each refused ─────────────────────────────────────────────

    function test_revert_attesterZeroTurnsItOff() public {
        _standard();
        vm.expectEmit(true, false, false, false, diamond);
        emit BondAttesterSet(address(0));
        B.setBondAttester(address(0));
        (address a, bool on) = B.bondFromEscrowConfig();
        assertEq(a, address(0));
        assertFalse(on);
        _expectPayRevert(1e6, _registerCall(), "bond from escrow off");
    }

    function test_revert_onlyTheOwnerSetsTheAttester() public {
        vm.prank(registrant);
        vm.expectRevert("not the owner");
        B.setBondAttester(registrant);
    }

    function test_revert_paused() public {
        _standard();
        SettlementFacet(diamond).setPaused(true);
        (, bool on) = B.bondFromEscrowConfig();
        assertFalse(on);
        _expectPayRevert(1e6, _registerCall(), "paused");
    }

    function test_revert_senderIsNotTheRegistrant() public {
        _standard();
        bytes memory call = _registerCall();
        LibEscrowBond.BondFromEscrow memory p = _payment(1e6, call);
        (bytes memory os, bytes memory as_) = _sigs(p);
        (uint64 a, LibLedger.LeafProof[][] memory ps) = _proofs(owner_);
        vm.prank(address(0xBAD));
        vm.expectRevert("bond: sender is not the registrant");
        B.payBondFromEscrow(p, os, as_, a, ps, call);
    }

    /// deadline == now passes; one second later it does not.
    function test_revert_expired() public {
        _standard();
        bytes memory call = _registerCall();
        LibEscrowBond.BondFromEscrow memory p = _payment(1e6, call);
        (bytes memory os, bytes memory as_) = _sigs(p);
        vm.warp(p.deadline + 1);
        _expectSendRevert(p, os, as_, call, "bond: expired");
        vm.warp(p.deadline);
        _send(p, os, as_, call);
    }

    /// now + 1 hour passes; one second more does not.
    function test_revert_deadlineTooFar() public {
        _standard();
        bytes memory call = _registerCall();
        LibEscrowBond.BondFromEscrow memory p = _payment(1e6, call);
        p.deadline = _now() + 1 hours + 1;
        (bytes memory os, bytes memory as_) = _sigs(p);
        _expectSendRevert(p, os, as_, call, "bond: deadline too far");
        p.deadline = _now() + 1 hours;
        (os, as_) = _sigs(p);
        _send(p, os, as_, call);
    }

    function test_revert_wrongCallHash() public {
        _standard();
        bytes memory call = _registerCall();
        LibEscrowBond.BondFromEscrow memory p = _payment(1e6, call);
        (bytes memory os, bytes memory as_) = _sigs(p);
        _expectSendRevert(p, os, as_, _registerCall(), "bond: call does not match");
        p.callHash = keccak256(hex"aabbcc");
        (os, as_) = _sigs(p);
        _expectSendRevert(p, os, as_, hex"aabbcc", "bond: call does not match");
    }

    /// Only the six registrations: not deposits, jobs, withdrawals, the relays or itself.
    function test_revert_selectorNotAllowed() public {
        _standard();
        bytes[] memory calls = new bytes[](6);
        calls[0] = abi.encodeCall(LedgerFacet.depositUSDC, (1e6));
        calls[1] = abi.encodeCall(LedgerFacet.depositUSDCFor, (registrant, 1e6));
        calls[2] = abi.encodeCall(LedgerFacet.executeWithdraw, (0, new LibLedger.LeafProof[](0)));
        calls[3] = abi.encodeWithSelector(MinerRegistryFacet.registerMinerFor.selector, owner_);
        calls[4] = abi.encodeWithSelector(EscrowBondFacet.payBondFromEscrow.selector);
        calls[5] = abi.encodeWithSelector(JobFacet.createJob.selector);
        for (uint256 i = 0; i < calls.length; i++) {
            _expectPayRevert(1e6, calls[i], "bond: call not allowed");
        }
    }

    function test_revert_badOwnerSignature() public {
        _standard();
        bytes memory call = _registerCall();
        LibEscrowBond.BondFromEscrow memory p = _payment(1e6, call);
        (bytes32 od, bytes32 ad) = B.bondFromEscrowDigests(p);
        bytes memory as_ = _sign(ATTESTER_KEY, ad);
        _expectSendRevert(p, "", as_, call, "bond: bad owner signature");
        _expectSendRevert(p, _sign(ATTESTER_KEY, od), as_, call, "bond: bad owner signature");
        _expectSendRevert(p, hex"1234", as_, call, "bond: bad owner signature");
        // The owner's signature over another amount.
        LibEscrowBond.BondFromEscrow memory q = _payment(2e6, call);
        (bytes32 qd,) = B.bondFromEscrowDigests(q);
        _expectSendRevert(p, _sign(OWNER_KEY, qd), as_, call, "bond: bad owner signature");
    }

    function test_revert_badAttesterSignature() public {
        _standard();
        bytes memory call = _registerCall();
        LibEscrowBond.BondFromEscrow memory p = _payment(1e6, call);
        (bytes32 od, bytes32 ad) = B.bondFromEscrowDigests(p);
        bytes memory os = _sign(OWNER_KEY, od);
        _expectSendRevert(p, os, "", call, "bond: bad attester signature");
        _expectSendRevert(p, os, _sign(OWNER_KEY, ad), call, "bond: bad attester signature");
        // The attester's key over the owner's digest: the types differ.
        _expectSendRevert(p, os, _sign(ATTESTER_KEY, od), call, "bond: bad attester signature");
        // A self-made attestation: the user's own key as attester.
        _expectSendRevert(p, os, _sign(0xD00D, ad), call, "bond: bad attester signature");
    }

    function test_revert_replayedAndWrongNonce() public {
        _standard();
        bytes memory call = _registerCall();
        LibEscrowBond.BondFromEscrow memory p = _payment(1e6, call);
        (bytes memory os, bytes memory as_) = _sigs(p);
        _send(p, os, as_, call);
        _expectSendRevert(p, os, as_, call, "bond: nonce mismatch");
        p.nonce = 5;
        (os, as_) = _sigs(p);
        _expectSendRevert(p, os, as_, call, "bond: nonce mismatch");
    }

    function test_revert_badAmount() public {
        _standard();
        _expectPayRevert(0, _registerCall(), "bond: bad amount");
        _expectPayRevert(uint256(type(uint64).max) + 1, _registerCall(), "bond: bad amount");
    }

    /// The bond is $1; paying $2 leaves $1 in the registrant's wallet.
    function test_revert_callTakesLessThanTheAmount() public {
        _standard();
        _expectPayRevert(2e6, _registerCall(), "bond: the call did not take the whole amount");
        // updateMiner with no growth takes nothing.
        usdc.mint(registrant, 1e6);
        _openRegistration();
        vm.prank(registrant);
        uint256 id = MinerRegistryFacet(diamond)
            .registerMiner("ipfs://m", bytes32(++yamlNonce), registrant, 10_000, _intents(1));
        bytes memory call = abi.encodeCall(
            MinerRegistryFacet.updateMiner, (id, "ipfs://m", bytes32(++yamlNonce), registrant, 10_000, _intents(1))
        );
        _expectPayRevert(1, call, "bond: the call did not take the whole amount");
    }

    /// The registration's own revert comes back, and nothing is debited.
    function test_revert_registrationRevertBubbles() public {
        _standard();
        bytes memory call = abi.encodeCall(
            MinerRegistryFacet.registerMiner, ("ipfs://m", bytes32(++yamlNonce), address(0), 10_000, _intents(1))
        );
        LibEscrowBond.BondFromEscrow memory p = _payment(1e6, call);
        (bytes memory os, bytes memory as_) = _sigs(p);
        (uint64 a, LibLedger.LeafProof[][] memory ps) = _proofs(owner_);
        vm.prank(registrant);
        vm.expectRevert("MinerRegistryFacet: zero fee address");
        B.payBondFromEscrow(p, os, as_, a, ps, call);
        assertEq(_withdrawn(owner_), 0);
        assertEq(B.bondNonce(owner_), 0);
    }

    function test_revert_staleActiveSeq() public {
        _standard();
        bytes memory call = _registerCall();
        LibEscrowBond.BondFromEscrow memory p = _payment(1e6, call);
        (bytes memory os, bytes memory as_) = _sigs(p);
        (uint64 a, LibLedger.LeafProof[][] memory ps) = _proofs(owner_);
        _submit(_leaf(owner_, 2e6)); // a newer root activates
        vm.prank(registrant);
        vm.expectRevert("ledger: stale proof, fetch a new one");
        B.payBondFromEscrow(p, os, as_, a, ps, call);
    }

    /// A pending root needs its proof; an extra one is refused too.
    function test_revert_pendingRootProofs() public {
        _setDelay(1 hours);
        _fund(owner_, 10e6);
        uint64 s1 = _submit(_leaf(owner_, 2e6));
        vm.warp(_now() + 1 hours);
        L.activateLedger(s1);
        uint64 s2 = _submit(_leaf(owner_, 5e6));
        bytes memory call = _registerCall();
        LibEscrowBond.BondFromEscrow memory p = _payment(1e6, call);
        (bytes memory os, bytes memory as_) = _sigs(p);
        LibLedger.LeafProof[][] memory ps = new LibLedger.LeafProof[][](1);
        ps[0] = _proofIn(s1, owner_);
        vm.startPrank(registrant);
        vm.expectRevert("ledger: proofs do not match the pending roots");
        B.payBondFromEscrow(p, os, as_, s1, ps, call);
        ps = new LibLedger.LeafProof[][](3);
        (ps[0], ps[1], ps[2]) = (_proofIn(s1, owner_), _proofIn(s2, owner_), _proofIn(s2, owner_));
        vm.expectRevert("ledger: proofs do not match the pending roots");
        B.payBondFromEscrow(p, os, as_, s1, ps, call);
        vm.expectRevert("ledger: proofs do not match the pending roots");
        B.payBondFromEscrow(p, os, as_, s1, new LibLedger.LeafProof[][](0), call);
        // A proof from the wrong tree.
        ps = new LibLedger.LeafProof[][](2);
        (ps[0], ps[1]) = (_proofIn(s1, owner_), _proofIn(s1, owner_));
        vm.expectRevert("ledger: invalid proof");
        B.payBondFromEscrow(p, os, as_, s1, ps, call);
        vm.stopPrank();
    }

    /// Bound = deposited + active credits − the highest pending charge − withdrawn − requested.
    /// 10 − 5 = 5 passes exactly; 5 + 1 base unit does not.
    function test_revert_amountOverTheBound_pendingCharge() public {
        _setDelay(1 hours);
        _fund(owner_, 10e6);
        uint64 s1 = _submit(_leaf(owner_, 2e6));
        vm.warp(_now() + 1 hours);
        L.activateLedger(s1);
        _submit(_leaf(owner_, 5e6));
        _submit(_leaf(owner_, 4e6)); // lower than the one before: the max counts
        _minerBond(5e6 + 1);
        _expectPayRevert(5e6 + 1, _registerCall(), "bond: amount above the rooted escrow balance");
        _minerBond(5e6);
        _pay(5e6, _registerCall());
    }

    function test_revert_amountOverTheBound_openRequest() public {
        _standard();
        vm.prank(owner_);
        L.requestWithdraw(7e6);
        _minerBond(1e6 + 1);
        _expectPayRevert(1e6 + 1, _registerCall(), "bond: amount above the rooted escrow balance");
        _minerBond(1e6);
        _pay(1e6, _registerCall());
        (,, uint256 q,) = L.ledgerAccount(owner_);
        assertEq(q, 7e6, "the request stays");
    }

    /// Credits count from the active root only.
    function test_pay_activeCreditsCount_pendingCreditsDoNot() public {
        _setDelay(1 hours);
        _fund(owner_, 1e6);
        usdc.mint(diamond, 3e6); // x402 USDC the credits come from
        LedgerTree.Leaf[] memory ls = new LedgerTree.Leaf[](1);
        ls[0] = LedgerTree.Leaf(owner_, 0, 2e6);
        uint64 s1 = _submit(ls, 2e6);
        vm.warp(_now() + 1 hours);
        L.activateLedger(s1);
        ls[0] = LedgerTree.Leaf(owner_, 0, 3e6);
        _submit(ls, 3e6); // pending: its extra credit does not count
        _minerBond(3e6 + 1);
        _expectPayRevert(3e6 + 1, _registerCall(), "bond: amount above the rooted escrow balance");
        _minerBond(3e6);
        _pay(3e6, _registerCall());
    }

    /// A vetoed pending root takes no proof and its charge does not count.
    function test_pay_vetoedRootIgnored() public {
        _setDelay(1 hours);
        _fund(owner_, 10e6);
        uint64 s1 = _submit(_leaf(owner_, 2e6));
        vm.warp(_now() + 1 hours);
        L.activateLedger(s1);
        _submit(_leaf(owner_, 9e6));
        EntitlementFacet(diamond).vetoEntitlementRoots(epoch);
        _minerBond(8e6);
        _pay(8e6, _registerCall());
    }

    /// Never more than all depositors are owed: a bad root that activated
    /// overdrew another account, so the liability (7) is below the owner's room (10).
    function test_revert_overTheEscrowLiability() public {
        _fund(owner_, 10e6);
        LedgerTree.Leaf[] memory ls = new LedgerTree.Leaf[](2);
        (ls[0], ls[1]) = (LedgerTree.Leaf(address(0x1), 3e6, 0), LedgerTree.Leaf(owner_, 0, 0));
        _submit(ls);
        assertEq(_liability(), 7e6);
        _minerBond(7e6 + 1);
        _expectPayRevert(7e6 + 1, _registerCall(), "bond: amount above the rooted escrow balance");
        _minerBond(7e6);
        _pay(7e6, _registerCall());
    }

    /// The USDC transfer calls back in: the lock refuses the inner payment.
    function test_revert_reentry() public {
        ReentrantUSDC t = new ReentrantUSDC();
        L.setUSDCToken(address(t)); // nothing owed yet
        t.mint(owner_, 10e6);
        vm.startPrank(owner_);
        t.approve(diamond, 10e6);
        L.depositUSDC(10e6);
        vm.stopPrank();
        vm.prank(registrant);
        t.approve(diamond, type(uint256).max);
        _submit(_leaf(owner_, 2e6));

        bytes memory call = _registerCall();
        LibEscrowBond.BondFromEscrow memory p = _payment(1e6, call);
        (bytes memory os, bytes memory as_) = _sigs(p);
        (uint64 a, LibLedger.LeafProof[][] memory ps) = _proofs(owner_);
        t.arm(diamond, abi.encodeCall(EscrowBondFacet.payBondFromEscrow, (p, os, as_, a, ps, call)));
        vm.prank(registrant);
        vm.expectRevert("bond: re-entered");
        B.payBondFromEscrow(p, os, as_, a, ps, call);
        // Unarmed, the same payment goes through.
        t.arm(address(0), "");
        _send(p, os, as_, call);
        assertEq(_withdrawn(owner_), 1e6);
    }

    // ── Key safety ───────────────────────────────────────────────────────────

    /// A debit at the exact bound leaves every live root unchallengeable (kind 2).
    function test_safety_noOverdrawnChallengeAfterADebit() public {
        _setDelay(1 hours);
        _fund(owner_, 10e6);
        uint64 s1 = _submit(_leaf(owner_, 2e6));
        vm.warp(_now() + 1 hours);
        L.activateLedger(s1);
        uint64 s2 = _submit(_leaf(owner_, 6e6));
        _minerBond(4e6);
        _pay(4e6, _registerCall());
        LibLedger.LeafProof memory leaf = _proofIn(s2, owner_)[0];
        vm.expectRevert("ledger: no violation");
        LedgerChallengeFacet(diamond).challengeOverdrawn(s2, leaf);
        // The pending root activates and the books balance.
        vm.warp(_now() + 1 hours);
        L.activateLedger(s2);
        assertEq(L.ledgerBalance(owner_, s2, _proofIn(s2, owner_)), 0);
        assertEq(_liability(), 0);
    }

    /// Withdrawals pay the right remainder afterwards (cutoff and fallback paths).
    function test_safety_withdrawPaysTheRemainder() public {
        _standard();
        _pay(1e6, _registerCall());
        vm.prank(owner_);
        L.requestWithdraw(100e6);
        vm.warp(_now() + 30 minutes);
        uint64 s = _submit(_leaf(owner_, 2e6));
        vm.prank(owner_);
        assertEq(L.executeWithdraw(s, _proofIn(s, owner_)), 7e6, "10 - 2 charged - 1 bond");
        assertEq(_liability(), 0);
    }

    function test_safety_fallbackPaysTheRemainder() public {
        _setDelay(1 hours);
        _fund(owner_, 10e6);
        uint64 s1 = _submit(_leaf(owner_, 2e6));
        vm.warp(_now() + 1 hours);
        L.activateLedger(s1);
        _pay(1e6, _registerCall());
        vm.prank(owner_);
        L.requestWithdraw(100e6);
        vm.warp(_now() + 7 days);
        (uint64 a, LibLedger.LeafProof[][] memory ps) = _proofs(owner_);
        vm.prank(owner_);
        assertEq(L.executeWithdrawFallback(a, ps), 7e6);
    }

    /// bondNonce sits in the account slot's top 32 bits, and the old
    /// field-by-field writes (request, cancel, deposit, withdraw) keep it.
    function test_storage_bondNonceSharesTheAccountSlot() public {
        _standard();
        _pay(1e6, _registerCall());
        _pay(100_000, _registerCall()); // the second registration's intent: $0.10
        bytes32 slot = keccak256(abi.encode(owner_, uint256(LibLedger.POSITION) + 3));
        assertEq(uint256(vm.load(diamond, slot)) >> 224, 2);
        assertEq(uint64(uint256(vm.load(diamond, slot)) >> 64), 1_100_000, "withdrawn");
        vm.startPrank(owner_);
        L.requestWithdraw(1e6);
        L.cancelWithdraw();
        vm.stopPrank();
        _fund(owner_, 1e6);
        vm.prank(owner_);
        L.requestWithdraw(1e6);
        vm.warp(_now() + 30 minutes);
        uint64 s = _submit(_leaf(owner_, 2e6));
        vm.prank(owner_);
        L.executeWithdraw(s, _proofIn(s, owner_));
        assertEq(B.bondNonce(owner_), 2);
        assertEq(uint256(vm.load(diamond, slot)) >> 224, 2);
    }

    /// The digests are EIP-712 over LibMetaTx's domain, as a wallet computes them.
    function test_digests_matchEip712() public view {
        LibEscrowBond.BondFromEscrow memory p =
            LibEscrowBond.BondFromEscrow(owner_, registrant, 1_230_000, keccak256("call"), 7, 1_800_000_000);
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("Telegraph"),
                keccak256("1"),
                block.chainid,
                diamond
            )
        );
        bytes32 ph = keccak256(
            abi.encode(
                keccak256(
                    "BondFromEscrow(address owner,address registrant,uint256 amount,bytes32 callHash,uint256 nonce,uint256 deadline)"
                ),
                p.owner,
                p.registrant,
                p.amount,
                p.callHash,
                p.nonce,
                p.deadline
            )
        );
        bytes32 ah = keccak256(
            abi.encode(
                keccak256(
                    "BondAttestation(BondFromEscrow payment)BondFromEscrow(address owner,address registrant,uint256 amount,bytes32 callHash,uint256 nonce,uint256 deadline)"
                ),
                ph
            )
        );
        (bytes32 od, bytes32 ad) = B.bondFromEscrowDigests(p);
        assertEq(od, keccak256(abi.encodePacked(hex"1901", domain, ph)));
        assertEq(ad, keccak256(abi.encodePacked(hex"1901", domain, ah)));
    }

    /// The same vector pkg/ledger checks (bond_test.go): chain 31337, a fixed diamond.
    function test_digests_sharedVector() public pure {
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("Telegraph"),
                keccak256("1"),
                uint256(31337),
                address(0x00000000000000000000000000000000000D1a40)
            )
        );
        bytes32 ph = keccak256(
            abi.encode(
                LibEscrowBond.PAYMENT_TYPEHASH,
                address(0x1111111111111111111111111111111111111111),
                address(0x2222222222222222222222222222222222222222),
                uint256(1_230_000),
                keccak256("call"),
                uint256(7),
                uint256(1_800_000_000)
            )
        );
        assertEq(
            keccak256(abi.encodePacked(hex"1901", domain, ph)),
            0x35b0fe00cfac869100ab7177a0d8588f94ed5afe2560955d80418094b99539b5
        );
        assertEq(
            keccak256(abi.encodePacked(hex"1901", domain, LibEscrowBond.attestationHash(ph))),
            0xe9b5b16d8aeada6864e6aa05def78a55f37a5bde7c87031e55956dfedc1e9e99
        );
    }

    // ── Fuzz ─────────────────────────────────────────────────────────────────

    /// Any deposit, active and pending charges, request and amount: a payment
    /// goes through exactly when it fits the bound, and then no live root is
    /// challengeable as overdrawn.
    function testFuzz_boundAndNoOverdraw(uint64 dep, uint64 c1, uint64 c2, uint64 req, uint64 amount) public {
        dep = uint64(bound(dep, 1, 1e12));
        c1 = uint64(bound(c1, 0, dep));
        c2 = uint64(bound(c2, c1, dep)); // charges never decrease
        req = uint64(bound(req, 0, dep));
        amount = uint64(bound(amount, 1, dep));
        _setDelay(1 hours);
        _fund(owner_, dep);
        uint64 s1 = _submit(_leaf(owner_, c1));
        vm.warp(_now() + 1 hours);
        L.activateLedger(s1);
        uint64 s2 = _submit(_leaf(owner_, c2));
        if (req > 0) {
            vm.prank(owner_);
            L.requestWithdraw(req);
        }
        uint256 room = uint256(dep) > uint256(c2) + req ? uint256(dep) - c2 - req : 0;
        _minerBond(amount);
        if (amount > room) {
            _expectPayRevert(amount, _registerCall(), "bond: amount above the rooted escrow balance");
            return;
        }
        _pay(amount, _registerCall());
        LibLedger.LeafProof memory leaf = _proofIn(s2, owner_)[0];
        vm.expectRevert("ledger: no violation");
        LedgerChallengeFacet(diamond).challengeOverdrawn(s2, leaf);
    }
}
