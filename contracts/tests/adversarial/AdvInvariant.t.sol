// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./AdvEconBase.sol";

/// Random order of user, agent, node and outsider steps over escrow, jobs,
/// x402, entitlement roots and claims. The node is honest; the order is not.
contract EconHandler is Test {
    uint256 internal constant USDC = 1e6;
    address internal immutable diamond;
    address internal immutable node;
    SimpleERC20 internal immutable usdc;
    address internal constant EVAL = address(0xE7A1);
    address[4] internal actors = [address(0x1000), address(0x2000), address(0x3000), address(0x4000)];

    uint256 internal epoch;
    uint64[4] public usage;
    uint64[4] public credit;
    uint64 internal booked;
    mapping(uint256 => uint64[4]) internal usageAt; // by seq
    mapping(uint256 => uint64[4]) internal creditAt;
    mapping(uint256 => LibEntitlement.Roots) internal rootsOf; // by epoch
    uint256[] internal jobs;
    uint256 public claimedByEval;
    uint256[5] public ran; // activations, entitlement activations, withdrawals, jobs ended, submits

    uint256[2] internal minerIds;

    constructor(address d, address n, address token, uint256 m1, uint256 m2) {
        (diamond, node, usdc) = (d, n, SimpleERC20(token));
        minerIds = [m1, m2];
    }

    function _now() internal view returns (uint256) {
        return vm.getBlockTimestamp();
    }

    function _acct(uint256 i) internal view returns (uint256 dep, uint256 wd, uint256 req) {
        (dep, wd, req,) = LedgerFacet(diamond).ledgerAccount(actors[i]);
    }

    function deposit(uint256 who, uint256 amount) external {
        address u = actors[who % 4];
        amount = bound(amount, 1, 100 * USDC);
        usdc.mint(u, amount);
        vm.startPrank(u);
        usdc.approve(diamond, type(uint256).max);
        LedgerFacet(diamond).depositUSDC(amount);
        vm.stopPrank();
    }

    /// An ask the node serves only within the balance less the open request.
    function ask(uint256 who, uint256 price) external {
        uint256 i = who % 4;
        price = bound(price, 1, 5 * USDC);
        (uint256 dep, uint256 wd, uint256 req) = _acct(i);
        if (dep + credit[i] < uint256(usage[i]) + wd + req + price) return;
        usage[i] += uint64(price);
    }

    function x402(uint256 who, uint256 paid, uint256 served) external {
        paid = bound(paid, 1, 5 * USDC);
        served = bound(served, 0, paid);
        usdc.mint(diamond, paid);
        booked += uint64(served);
        credit[who % 4] += uint64(paid - served);
    }

    function _leaves() internal view returns (LedgerTree.Leaf[] memory ls) {
        ls = new LedgerTree.Leaf[](4);
        for (uint256 i = 0; i < 4; i++) {
            ls[i] = LedgerTree.Leaf(actors[i], usage[i], credit[i]);
        }
    }

    function _leavesAt(uint256 seq) internal view returns (LedgerTree.Leaf[] memory ls) {
        ls = new LedgerTree.Leaf[](4);
        for (uint256 i = 0; i < 4; i++) {
            ls[i] = LedgerTree.Leaf(actors[i], usageAt[seq][i], creditAt[seq][i]);
        }
    }

    /// The node's block: every ask and x402 so far, and entitlement roots
    /// that give the evaluator class to EVAL and the miner class to the Treasury.
    function submit() external {
        vm.warp(_now() + 4 hours);
        LedgerTree.Leaf[] memory ls = _leaves();
        LibLedger.Header memory h = LedgerTree.header(LedgerTree.build(ls), 4, booked, _now());
        (uint256 mIn, uint256 eIn,) = RevenueFacet(diamond).revenuePools();
        LibEntitlement.Roots memory r;
        r.evaluatorRoot = LibEntitlement.accountLeaf(EVAL, eIn);
        r.evaluatorTotal = eIn;
        r.minerToTreasury = mIn;
        vm.prank(node);
        try SettlementFacet(diamond).submitEpoch(epoch + 1, LibEntitlement.protocolStateRoot(r), "", 0, 0, h) {
            epoch++;
            ran[4]++;
            uint256 seq = SettlementFacet(diamond).stateSequence();
            (usageAt[seq], creditAt[seq], rootsOf[epoch]) = (usage, credit, r);
        } catch {}
    }

    function activate(uint256 back) external {
        uint256 latest = SettlementFacet(diamond).stateSequence();
        if (latest == 0) return;
        uint256 seq = latest - bound(back, 0, latest - 1);
        uint256 at = uint256(LedgerFacet(diamond).ledgerRoot(uint64(seq)).acceptedAt) + 6 hours;
        if (_now() < at) vm.warp(at);
        try LedgerFacet(diamond).activateLedger(uint64(seq)) {
            ran[0]++;
        } catch {}
    }

    function publish(uint256 back) external {
        if (epoch == 0) return;
        uint256 e = epoch - bound(back, 0, epoch - 1);
        try EntitlementFacet(diamond).publishEntitlementRoots(e, rootsOf[e]) {} catch {}
        if (back % 2 == 0) vm.warp(_now() + 6 hours);
        try EntitlementFacet(diamond).activateEntitlementRoots(e, rootsOf[e]) {
            ran[1]++;
        } catch {}
    }

    function claim() external {
        (LibEntitlement.Roots memory r,, bool live) = EntitlementFacet(diamond).entitlementRoots();
        if (!live) return;
        try EntitlementFacet(diamond).claimEvaluatorEntitlement(EVAL, r.evaluatorTotal, new bytes32[](0)) returns (
            uint256 p
        ) {
            claimedByEval += p;
        } catch {}
        try TreasuryFacet(diamond).claimProtocolFees() {} catch {}
    }

    function request(uint256 who, uint256 amount) external {
        vm.prank(actors[who % 4]);
        LedgerFacet(diamond).requestWithdraw(bound(amount, 1, 300 * USDC));
    }

    function execute(uint256 who) external {
        uint256 i = who % 4;
        uint64 seq = LedgerFacet(diamond).activeLedgerRoot().seq;
        if (seq == 0) return;
        LedgerTree.Leaf[] memory ls = _leavesAt(seq);
        LibLedger.LeafProof[] memory p = LedgerTree.proofOf(LedgerTree.build(ls), ls, actors[i]);
        vm.prank(actors[i]);
        try LedgerFacet(diamond).executeWithdraw(seq, p) {
            ran[2]++;
        } catch {}
    }

    /// A whole exit: request, the next root covers it, it activates, execute.
    function withdrawFlow(uint256 who, uint256 amount) external {
        this.request(who, amount);
        vm.warp(_now() + 31 minutes);
        this.submit();
        this.activate(0);
        this.execute(who);
    }

    function createJob(uint256 who, uint256 cap) external {
        address u = actors[who % 4];
        cap = bound(cap, 1 * USDC, 3 * USDC);
        usdc.mint(u, cap);
        vm.startPrank(u);
        usdc.approve(diamond, type(uint256).max);
        OnChainData memory none;
        try JobFacet(diamond).createJobCapped(keccak256("FX_NOW_EUR"), none, address(0), cap) returns (uint256 id) {
            jobs.push(id);
        } catch {}
        vm.stopPrank();
    }

    function endJob(uint256 pick, uint256 how) external {
        if (jobs.length == 0) return;
        uint256 id = jobs[pick % jobs.length];
        uint256[] memory m = new uint256[](1 + how % 2);
        m[0] = minerIds[0];
        if (m.length == 2) m[1] = minerIds[1];
        OnChainData memory none;
        how = how % 4;
        if (how < 2) {
            vm.prank(node);
            try JobFacet(diamond).resolveJob(id, bytes32(id), m, "", 0, none) {
                ran[3]++;
            } catch {}
        } else if (how == 2) {
            vm.prank(node);
            try JobFacet(diamond).failJob(id, uint8(1 + pick % 3), "", 0) {} catch {}
        } else {
            vm.prank(JobFacet(diamond).getJob(id).agent);
            try JobFacet(diamond).cancelJob(id) {} catch {}
        }
    }

    function warp(uint256 dt) external {
        vm.warp(_now() + bound(dt, 1 minutes, 8 hours));
    }

    function ghost(uint256 i) external view returns (uint256 dep, uint256 wd, uint256 u, uint256 c) {
        (dep, wd,) = _acct(i);
        (u, c) = (usage[i], credit[i]);
    }
}

contract AdvInvariantTest is AdvEconBase {
    EconHandler internal h;

    function _reg(address who, string memory tag) internal returns (uint256) {
        string[] memory intents = new string[](1);
        intents[0] = FX;
        usdc.mint(who, 2 * USDC);
        vm.startPrank(who);
        usdc.approve(diamond, type(uint256).max);
        uint256 id = MinerRegistryFacet(diamond).registerMiner(tag, keccak256(bytes(tag)), who, 1 * USDC, intents);
        vm.stopPrank();
        return id;
    }

    function setUp() public override {
        super.setUp();
        uint256 m1 = _reg(address(0x3141), "ipfs://3141");
        uint256 m2 = _reg(address(0x3142), "ipfs://3142");
        h = new EconHandler(diamond, node, address(usdc), m1, m2);
        vm.prank(owner);
        TreasuryFacet(diamond).setTreasury(treasury);
        targetContract(address(h));
    }

    /// Shows the run reached the money paths (forge test -vv).
    function afterInvariant() public view {
        console.log("activations", h.ran(0), "entitlement activations", h.ran(1));
        console.log("withdrawals", h.ran(2), "jobs resolved", h.ran(3));
        console.log("submits", h.ran(4), "evaluator claimed", h.claimedByEval());
    }

    /// The diamond always holds every USDC it owes (escrow, job budgets,
    /// queued job USDC, unclaimed shares, fees, bonds).
    /// forge-config: default.invariant.runs = 128
    /// forge-config: default.invariant.depth = 80
    function invariant_solvent() public view {
        assertGe(_slack(), 0, "USDC held below obligations");
    }

    /// Claims never pass a class total, and totals never pass what was split.
    /// forge-config: default.invariant.runs = 128
    /// forge-config: default.invariant.depth = 80
    function invariant_classBounds() public view {
        (LibEntitlement.Roots memory r,,) = EntitlementFacet(diamond).entitlementRoots();
        (uint256 mc, uint256 ec) = EntitlementFacet(diamond).entitlementClaimed();
        (uint256 mIn, uint256 eIn, uint256 unclaimed) = _pools();
        assertLe(mc, r.minerTotal);
        assertLe(ec, r.evaluatorTotal);
        assertLe(r.minerTotal + r.minerToTreasury, mIn);
        assertLe(r.evaluatorTotal + r.evaluatorToTreasury, eIn);
        assertEq(unclaimed, mIn + eIn - mc - ec - r.minerToTreasury - r.evaluatorToTreasury, "unclaimed drifted");
        assertEq(h.claimedByEval(), ec);
    }

    /// No account is ever paid out past its own deposits and credits less what
    /// the node charged it.
    /// forge-config: default.invariant.runs = 128
    /// forge-config: default.invariant.depth = 80
    function invariant_noWithdrawalAboveEntitlement() public view {
        for (uint256 i = 0; i < 4; i++) {
            (uint256 dep, uint256 wd, uint256 u, uint256 c) = h.ghost(i);
            assertLe(wd + u, dep + c, "an account was paid past its balance");
        }
    }
}
