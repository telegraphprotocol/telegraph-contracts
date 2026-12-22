// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./AdvEconBase.sol";

/// USDC as Circle's can behave plus a transfer hook: a blacklist (L9) and an
/// ERC-777-style call to the recipient, to try re-entry on every payout.
contract EvilUSDC {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    mapping(address => bool) public blacklisted;
    uint8 public constant decimals = 6;

    function mint(address to, uint256 a) external {
        balanceOf[to] += a;
    }

    function setBlacklisted(address a, bool b) external {
        blacklisted[a] = b;
    }

    function approve(address s, uint256 a) external returns (bool) {
        allowance[msg.sender][s] = a;
        return true;
    }

    function transfer(address to, uint256 a) external returns (bool) {
        _move(msg.sender, to, a);
        return true;
    }

    function transferFrom(address f, address to, uint256 a) external returns (bool) {
        if (allowance[f][msg.sender] != type(uint256).max) allowance[f][msg.sender] -= a;
        _move(f, to, a);
        return true;
    }

    function _move(address f, address t, uint256 a) internal {
        require(!blacklisted[f] && !blacklisted[t], "blacklisted");
        balanceOf[f] -= a;
        balanceOf[t] += a;
        if (t.code.length > 0) {
            (bool ok,) = t.call(abi.encodeWithSignature("onTokenReceived(uint256)", a));
            ok; // the diamond has no such function
        }
    }
}

/// A wallet contract that re-enters the diamond once, from a token hook or a job callback.
contract Reenterer {
    address internal immutable d;
    bytes internal again;
    bool public tried;
    bool public ok;
    bytes public err;

    constructor(address d_) {
        d = d_;
    }

    function exec(address t, bytes calldata data) external returns (bytes memory r) {
        bool s;
        (s, r) = t.call(data);
        if (!s) {
            assembly {
                revert(add(r, 32), mload(r))
            }
        }
    }

    function arm(bytes calldata data) external {
        (again, tried, ok) = (data, false, false);
    }

    function _once() internal {
        if (again.length == 0 || tried) return;
        tried = true;
        (ok, err) = d.call(again);
    }

    function onTokenReceived(uint256) external {
        _once();
    }

    function subnetMessage(uint256, bool, OnChainData calldata, string calldata) external {
        _once();
    }
}

/// Claims and escrow: double-claim, over-claim, claim for another, re-entry
/// through the token and job callbacks, a USDC blacklist, request griefing,
/// bond release timing, job budget bounds.
contract AdvClaimsTest is AdvEconBase {
    EvilUSDC internal evil;
    address internal evaluator = address(0xE7A1);
    address internal other = address(0x0723);

    function setUp() public override {
        super.setUp();
        evil = new EvilUSDC();
        vm.prank(owner);
        LedgerFacet(diamond).setUSDCToken(address(evil)); // nothing owed yet
        usdc = SimpleERC20(address(evil));
    }

    /// Epoch 1 charges `who` 100 USDC (revenue 40/40/20); epoch 2 commits `r`.
    function _revenueThenRoots(address who, LibEntitlement.Roots memory r) internal returns (uint256 epoch2) {
        _deposit(who, 100 * USDC);
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        _activateAt(s1);
        (uint64 s2,) = _submit(_ls(_l(who, 100 * USDC, 0)));
        _activateAt(s2);
        _submit(_ls(_l(who, 100 * USDC, 0)), 0, r);
        epoch2 = epochN;
        EntitlementFacet(diamond).publishEntitlementRoots(epoch2, r);
        vm.warp(_now() + 6 hours);
        EntitlementFacet(diamond).activateEntitlementRoots(epoch2, r);
    }

    // ── Claims ───────────────────────────────────────────────────────────────

    function test_doubleClaimAndOverClaim() public {
        LibEntitlement.Roots memory r = _roots(evaluator, 40 * USDC, 0, 0, 40 * USDC, 0);
        _revenueThenRoots(victim, r);
        bytes32[] memory none = new bytes32[](0);
        assertEq(EntitlementFacet(diamond).claimEvaluatorEntitlement(evaluator, 40 * USDC, none), 40 * USDC);
        vm.expectRevert(bytes("nothing to claim"));
        EntitlementFacet(diamond).claimEvaluatorEntitlement(evaluator, 40 * USDC, none);
        vm.expectRevert(bytes("invalid evaluator proof"));
        EntitlementFacet(diamond).claimEvaluatorEntitlement(evaluator, 41 * USDC, none);
        assertEq(evil.balanceOf(evaluator), 40 * USDC);
        assertGe(_slack(), 0);
    }

    /// A claim anyone sends pays the leaf's address, never the sender.
    function test_claimForSomeoneElsePaysTheLeaf() public {
        _revenueThenRoots(victim, _roots(evaluator, 40 * USDC, 0, 0, 40 * USDC, 0));
        vm.prank(attacker);
        EntitlementFacet(diamond).claimEvaluatorEntitlement(evaluator, 40 * USDC, new bytes32[](0));
        assertEq(evil.balanceOf(attacker), 0);
        assertEq(evil.balanceOf(evaluator), 40 * USDC);
    }

    /// Roots can never commit more than was split to a class, nor lower a total.
    function test_entitlementNeverExceedsCollected() public {
        _revenueThenRoots(victim, _roots(evaluator, 40 * USDC, 0, 0, 40 * USDC, 0));
        LibEntitlement.Roots memory r = _roots(evaluator, 41 * USDC, 0, 0, 40 * USDC, 0);
        _submit(_ls(_l(victim, 100 * USDC, 0)), 0, r);
        vm.expectRevert(bytes("evaluator total exceeds collected USDC"));
        EntitlementFacet(diamond).publishEntitlementRoots(epochN, r);
        r = _roots(evaluator, 39 * USDC, 0, 0, 40 * USDC, 0);
        _submit(_ls(_l(victim, 100 * USDC, 0)), 0, r);
        vm.expectRevert(bytes("entitlement total decreased"));
        EntitlementFacet(diamond).publishEntitlementRoots(epochN, r);
    }

    /// A node bug where leaves sum past the class total is first come, first
    /// paid (like M1 for escrow), bounded by the total: the late claimer waits.
    function test_overCommittedLeavesAreBoundedByTheClassTotal() public {
        bytes32 a = LibEntitlement.accountLeaf(evaluator, 30 * USDC);
        bytes32 b = LibEntitlement.accountLeaf(other, 30 * USDC);
        LibEntitlement.Roots memory r;
        r.evaluatorRoot = a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
        r.evaluatorTotal = 40 * USDC; // < 60 in the leaves
        r.minerToTreasury = 40 * USDC;
        _revenueThenRoots(victim, r);
        bytes32[] memory pa = new bytes32[](1);
        pa[0] = b;
        bytes32[] memory pb = new bytes32[](1);
        pb[0] = a;
        EntitlementFacet(diamond).claimEvaluatorEntitlement(evaluator, 30 * USDC, pa);
        vm.expectRevert(bytes("exceeds committed evaluator total"));
        EntitlementFacet(diamond).claimEvaluatorEntitlement(other, 30 * USDC, pb);
        assertGe(_slack(), 0);
    }

    // ── Re-entry through the token ──────────────────────────────────────────

    function test_reentrantTokenGainsNothing() public {
        Reenterer r = new Reenterer(diamond);
        evil.mint(address(r), 101 * USDC);
        r.exec(address(evil), abi.encodeCall(EvilUSDC.approve, (diamond, type(uint256).max)));
        r.exec(diamond, abi.encodeCall(LedgerFacet.depositUSDC, (100 * USDC)));
        // Withdraw: re-entering executeWithdraw finds no request.
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        _activateAt(s1);
        r.exec(diamond, abi.encodeCall(LedgerFacet.requestWithdraw, (100 * USDC)));
        vm.warp(_now() + 31 minutes);
        LedgerTree.Leaf[] memory ls = _ls(_l(address(r), 0, 0));
        (uint64 s2, LedgerTree.Node[][] memory T) = _submit(ls);
        _activateAt(s2);
        bytes memory w = abi.encodeCall(LedgerFacet.executeWithdraw, (s2, LedgerTree.proofOf(T, ls, address(r))));
        r.arm(w);
        r.exec(diamond, w);
        assertTrue(r.tried() && !r.ok(), "withdraw re-entry refused");
        assertEq(evil.balanceOf(address(r)), 101 * USDC);

        // Bond: re-entering withdrawMinerBond finds nothing released.
        bytes memory reg = abi.encodeCall(
            MinerRegistryFacet.registerMiner, ("https://m/y.yaml", keccak256("y"), address(r), 10_000, _intents(FX))
        );
        uint256 id = abi.decode(r.exec(diamond, reg), (uint256));
        r.exec(diamond, abi.encodeCall(MinerRegistryFacet.deregisterMiner, (id)));
        vm.warp(_now() + 2 days);
        bytes memory wb = abi.encodeCall(MinerRegistryFacet.withdrawMinerBond, ());
        r.arm(wb);
        r.exec(diamond, wb);
        assertTrue(r.tried() && !r.ok(), "bond re-entry refused");
        assertEq(evil.balanceOf(address(r)), 101 * USDC);

        // Claim and protocol fees: the second call finds nothing.
        LibEntitlement.Roots memory roots = _roots(address(r), 40 * USDC, 0, 0, 40 * USDC, 0);
        _revenueThenRoots(victim, roots);
        bytes memory c = abi.encodeCall(EntitlementFacet.claimEvaluatorEntitlement, (address(r), 40 * USDC, new bytes32[](0)));
        r.arm(c);
        r.exec(diamond, c);
        assertTrue(r.tried() && !r.ok(), "claim re-entry refused");
        vm.prank(owner);
        TreasuryFacet(diamond).setTreasury(payable(address(r)));
        bytes memory f = abi.encodeCall(TreasuryFacet.claimProtocolFees, ());
        r.arm(f);
        r.exec(diamond, f);
        assertTrue(r.tried() && !r.ok(), "fee re-entry refused");
        // fees owed: the validator's 20 plus the 40 the roots sent to the Treasury
        assertEq(evil.balanceOf(address(r)), 101 * USDC + 40 * USDC + 60 * USDC);
        assertGe(_slack(), 0);
    }

    // ── USDC blacklist (L9) ─────────────────────────────────────────────────

    /// A blacklisted user, evaluator, agent or Treasury stops only itself:
    /// others withdraw and claim, settlement and job refunds go on, and the
    /// owner moves the Treasury so the fees owed follow it.
    function test_blacklistBlocksOnlyTheBlacklisted() public {
        _deposit(other, 100 * USDC);
        _deposit(victim, 50 * USDC);
        evil.mint(attacker, 1 * USDC); // the job agent
        vm.prank(attacker);
        evil.approve(diamond, type(uint256).max);
        vm.prank(attacker);
        uint256 job = JobFacet(diamond).createJob(fxId, _noData(), address(0));
        _revenueThenRoots(victim, _roots(evaluator, 40 * USDC, 0, 0, 40 * USDC, 0));
        evil.setBlacklisted(victim, true);
        evil.setBlacklisted(evaluator, true);
        evil.setBlacklisted(treasury, true);
        evil.setBlacklisted(attacker, true);

        vm.prank(node);
        JobFacet(diamond).failJob(job, 1, "", 0); // refund is a ledger deposit, no transfer
        vm.expectRevert(bytes("blacklisted"));
        EntitlementFacet(diamond).claimEvaluatorEntitlement(evaluator, 40 * USDC, new bytes32[](0));
        vm.expectRevert(bytes("blacklisted"));
        TreasuryFacet(diamond).claimProtocolFees();
        vm.prank(owner);
        TreasuryFacet(diamond).setTreasury(payable(address(0x7EA6)));
        assertEq(TreasuryFacet(diamond).claimProtocolFees(), 60 * USDC);

        vm.prank(other);
        LedgerFacet(diamond).requestWithdraw(100 * USDC);
        vm.prank(victim);
        LedgerFacet(diamond).requestWithdraw(50 * USDC);
        vm.warp(_now() + 31 minutes);
        LedgerTree.Leaf[] memory ls = _ls(_l(victim, 100 * USDC, 0), _l(other, 0, 0));
        (uint64 s, LedgerTree.Node[][] memory T) = _submit(ls);
        _activateAt(s);
        vm.prank(victim);
        vm.expectRevert(bytes("blacklisted"));
        LedgerFacet(diamond).executeWithdraw(s, LedgerTree.proofOf(T, ls, victim));
        vm.prank(other);
        assertEq(LedgerFacet(diamond).executeWithdraw(s, LedgerTree.proofOf(T, ls, other)), 100 * USDC);
        assertGe(_slack(), 0);
    }

    // ── Request griefing ────────────────────────────────────────────────────

    /// Nothing an outsider does moves a victim's request or its clock.
    function test_outsiderCannotGriefARequest() public {
        _deposit(victim, 100 * USDC);
        vm.prank(victim);
        LedgerFacet(diamond).requestWithdraw(50 * USDC);
        (,, uint256 q0, uint256 at0) = LedgerFacet(diamond).ledgerAccount(victim);
        vm.warp(_now() + 1 hours);
        evil.mint(attacker, 10 * USDC);
        vm.startPrank(attacker);
        evil.approve(diamond, type(uint256).max);
        LedgerFacet(diamond).depositUSDCFor(victim, 1 * USDC);
        LedgerFacet(diamond).requestWithdraw(1 * USDC);
        LedgerFacet(diamond).cancelWithdraw();
        vm.expectRevert(bytes("No pending withdrawal"));
        LedgerFacet(diamond).executeWithdraw(0, new LibLedger.LeafProof[](0));
        vm.stopPrank();
        (,, uint256 q1, uint256 at1) = LedgerFacet(diamond).ledgerAccount(victim);
        assertEq(q1, q0);
        assertEq(at1, at0);
    }

    // ── Bond release timing ─────────────────────────────────────────────────

    /// A released bond keeps the unlock time it was given: raising the delay
    /// to 30 days afterwards does not re-lock it.
    function test_bondUnlockIsFixedAtRelease() public {
        evil.mint(victim, 10 * USDC);
        vm.startPrank(victim);
        evil.approve(diamond, type(uint256).max);
        uint256 id = MinerRegistryFacet(diamond).registerMiner("https://m/y.yaml", keccak256("y"), victim, 10_000, _intents(FX));
        MinerRegistryFacet(diamond).deregisterMiner(id);
        vm.expectRevert(bytes("bond still locked"));
        MinerRegistryFacet(diamond).withdrawMinerBond();
        vm.stopPrank();
        LibMinerBond.Params memory p = MinerRegistryFacet(diamond).minerBondParams();
        p.releaseDelay = 30 days;
        vm.prank(owner);
        MinerRegistryFacet(diamond).setMinerBondParams(p);
        vm.warp(_now() + 2 days);
        vm.prank(victim);
        assertEq(MinerRegistryFacet(diamond).withdrawMinerBond(), 1 * USDC);
    }

    // ── Jobs ────────────────────────────────────────────────────────────────

    function _regMiner(address who, string memory tag) internal returns (uint256 id) {
        string[] memory intents = new string[](1);
        intents[0] = FX;
        evil.mint(who, 2 * USDC);
        vm.startPrank(who);
        evil.approve(diamond, type(uint256).max);
        id = MinerRegistryFacet(diamond).registerMiner(tag, keccak256(bytes(tag)), who, 1 * USDC, intents);
        vm.stopPrank();
    }

    /// The agent's callback re-enters: resolving its other job is refused,
    /// cancelling it inside the lock is refused, after the lock it is its own
    /// cancel. Every case leaves the books whole.
    function test_jobCallbackReentryGainsNothing() public {
        Reenterer r = new Reenterer(diamond);
        evil.mint(address(r), 10 * USDC);
        r.exec(address(evil), abi.encodeCall(EvilUSDC.approve, (diamond, type(uint256).max)));
        bytes memory create = abi.encodeCall(JobFacet.createJob, (fxId, _noData(), address(r)));
        uint256 a = abi.decode(r.exec(diamond, create), (uint256));
        uint256 b = abi.decode(r.exec(diamond, create), (uint256));
        uint256 c = abi.decode(r.exec(diamond, create), (uint256));
        uint256[] memory m = new uint256[](1);
        m[0] = _regMiner(address(0x3141), "ipfs://3141");

        r.arm(abi.encodeCall(JobFacet.resolveJob, (b, bytes32("x"), m, "", 0, _noData())));
        vm.prank(node);
        JobFacet(diamond).resolveJob(a, bytes32("a"), m, "", 0, _noData());
        assertTrue(r.tried() && !r.ok(), "resolve from the callback refused");

        r.arm(abi.encodeCall(JobFacet.cancelJob, (b)));
        vm.prank(node);
        JobFacet(diamond).failJob(c, 1, "", 0);
        assertTrue(r.tried() && !r.ok(), "cancel inside the lock refused");

        vm.warp(_now() + 1 hours);
        uint256 d = abi.decode(r.exec(diamond, create), (uint256));
        r.arm(abi.encodeCall(JobFacet.cancelJob, (b)));
        vm.prank(node);
        JobFacet(diamond).resolveJob(d, bytes32("d"), m, "", 0, _noData());
        assertTrue(r.tried() && r.ok(), "own cancel after the lock is fine");
        assertEq(JobFacet(diamond).totalJobBudget(), 0);
        assertEq(RevenueFacet(diamond).pendingJobUSDC(), 2 * USDC);
        (uint256 dep,,,) = LedgerFacet(diamond).ledgerAccount(address(r));
        assertEq(dep, 2 * USDC, "c failed and b cancelled, both refunded to the ledger");
        assertGe(_slack(), 0);
    }

    /// The node key pays at most the agent's reserve, one call per distinct miner.
    function test_jobResolveIsBoundedByTheReserve() public {
        uint256 m1 = _regMiner(address(0x31), "ipfs://31");
        uint256 m2 = _regMiner(address(0x32), "ipfs://32");
        uint256 m3 = _regMiner(address(0x33), "ipfs://33");
        evil.mint(victim, 10 * USDC);
        vm.prank(victim);
        evil.approve(diamond, type(uint256).max);
        vm.prank(victim);
        uint256 j = JobFacet(diamond).createJobCapped(fxId, _noData(), address(0), 2_500_000);
        uint256[] memory three = new uint256[](3);
        (three[0], three[1], three[2]) = (m1, m2, m3);
        vm.startPrank(node);
        vm.expectRevert(bytes("over the job's budget"));
        JobFacet(diamond).resolveJob(j, bytes32("o"), three, "", 0, _noData());
        uint256[] memory dup = new uint256[](2);
        (dup[0], dup[1]) = (m1, m1);
        vm.expectRevert(bytes("duplicate miner"));
        JobFacet(diamond).resolveJob(j, bytes32("o"), dup, "", 0, _noData());
        uint256[] memory two = new uint256[](2);
        (two[0], two[1]) = (m1, m2);
        JobFacet(diamond).resolveJob(j, bytes32("o"), two, "", 0, _noData());
        vm.expectRevert(bytes("job not fundable"));
        JobFacet(diamond).failJob(j, 1, "", 0);
        vm.stopPrank();
        (uint256 dep,,,) = LedgerFacet(diamond).ledgerAccount(victim);
        assertEq(dep, 500_000, "the unused reserve went back to the agent's ledger");
        assertEq(RevenueFacet(diamond).pendingJobUSDC(), 2 * USDC);
    }

    /// Known outside A-L1, and its claim twin: activating a newer ledger root
    /// (or entitlement roots) just before a user's withdraw (or claim) makes
    /// it revert; a retry with the new proof pays in full. Only gas is lost.
    function test_frontRunActivationOnlyCostsARetry() public {
        _deposit(victim, 100 * USDC);
        (uint64 s1,) = _submit(new LedgerTree.Leaf[](0));
        _activateAt(s1);
        vm.prank(victim);
        LedgerFacet(diamond).requestWithdraw(100 * USDC);
        vm.warp(_now() + 31 minutes);
        LedgerTree.Leaf[] memory ls = _ls(_l(victim, 0, 0));
        (uint64 s2, LedgerTree.Node[][] memory T2) = _submit(ls);
        (uint64 s3, LedgerTree.Node[][] memory T3) = _submit(ls);
        _activateAt(s2);
        vm.warp(uint256(LedgerFacet(diamond).ledgerRoot(s3).acceptedAt) + 6 hours);
        vm.prank(attacker);
        LedgerFacet(diamond).activateLedger(s3); // front-runs the victim
        vm.prank(victim);
        vm.expectRevert(bytes("ledger: stale proof, fetch a new one"));
        LedgerFacet(diamond).executeWithdraw(s2, LedgerTree.proofOf(T2, ls, victim));
        vm.prank(victim);
        assertEq(LedgerFacet(diamond).executeWithdraw(s3, LedgerTree.proofOf(T3, ls, victim)), 100 * USDC);

        _revenueThenRoots(other, _roots(evaluator, 40 * USDC, 0, 0, 40 * USDC, 0));
        LibEntitlement.Roots memory next = _roots(evaluator, 80 * USDC, 0, 0, 80 * USDC, 0);
        _deposit(other, 100 * USDC);
        (uint64 s4,) = _submit(_ls(_l(other, 200 * USDC, 0)));
        _activateAt(s4);
        _submit(_ls(_l(other, 200 * USDC, 0)), 0, next);
        EntitlementFacet(diamond).publishEntitlementRoots(epochN, next);
        vm.warp(_now() + 6 hours);
        vm.prank(attacker);
        EntitlementFacet(diamond).activateEntitlementRoots(epochN, next); // front-runs the claim
        vm.expectRevert(bytes("invalid evaluator proof"));
        EntitlementFacet(diamond).claimEvaluatorEntitlement(evaluator, 40 * USDC, new bytes32[](0));
        assertEq(EntitlementFacet(diamond).claimEvaluatorEntitlement(evaluator, 80 * USDC, new bytes32[](0)), 80 * USDC);
    }

    function _noData() internal pure returns (OnChainData memory d) {}
}
