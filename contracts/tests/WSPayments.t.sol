// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../evm/libraries/LibEpochMeta.sol";
import "forge-std/Test.sol";
import "../evm/facets/LedgerFacet.sol";
import "./LedgerHeaders.sol";
import "../evm/facets/WebSocketFacet.sol";
import "../evm/facets/SettlementFacet.sol";
import "../evm/facets/JobFacet.sol";
import "../evm/facets/ValidatorRegistryFacet.sol";
import "../evm/libraries/DiamondStorage.sol";
import "../evm/libraries/LibEpochChain.sol";
import "../evm/libraries/LibDiamond.sol";

contract MockERC20 {
    string public name;
    string public symbol;
    uint8 public constant decimals = 6;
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

contract WSPaymentsHarness is
    LedgerFacet,
    WebSocketFacet,
    SettlementFacet,
    JobFacet,
    ValidatorRegistryFacet
{
    using DiamondStorage for DiamondStorage.AppStorage;

    function __setTokens(address usdc, address machina) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        ds.usdcToken = usdc;
        ds.machinaToken = machina;
    }

    // This suite isn't testing BLS/registry behavior, it relied on the old
    // implicit "no key registered = skip verification" dev-mode default,
    // now replaced by an explicit, strict-by-default bypass flag (merged
    // TEL-33/TEL-40 registry). Restoring the same "skip verification"
    // posture explicitly, matching this suite's actual intent.
    function __setBLSBypass(bool enabled) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        ds.blsBypassEpochEnabled = enabled;
        ds.blsBypassJobEnabled = enabled;
    }

    function __setTreasury(address payable t) external {
        DiamondStorage.getStorage().treasury = t;
    }

    function __setOwner(address o) external {
        LibDiamond.setContractOwner(o);
    }

    function __epochSettled(uint256 epochId) external view returns (bool) {
        return LibEpochMeta.settled(epochId);
    }

    function __epochRoot(uint256 epochId) external view returns (bytes32) {
        return DiamondStorage.getStorage().epochMerkleRoot[epochId];
    }

    function __setJobBasePrice(uint256 price) external {
        DiamondStorage.getStorage().jobBasePrice = price;
    }

}

contract WSPaymentsTest is Test {
    WSPaymentsHarness internal port;
    MockERC20 internal usdc;
    MockERC20 internal machina;

    address internal owner;
    address internal agent1;
    address internal agent2;
    address internal minerA;
    address internal minerB;

    function setUp() public {
        owner = address(this);
        agent1 = address(0xA1);
        agent2 = address(0xA2);
        minerA = address(0xB1);
        minerB = address(0xB2);

        port = new WSPaymentsHarness();
        usdc = new MockERC20("USD Coin", "USDC");
        machina = new MockERC20("Machina", "MAC");


        port.__setTokens(address(usdc), address(machina));
        port.__setBLSBypass(true);
        port.__setTreasury(payable(owner));

        port.__setOwner(owner);
        port.setSettlementOracle(owner); // the owner no longer submits as itself

        usdc.mint(agent1, 1_000_000_000);
        usdc.mint(agent2, 1_000_000_000);

        machina.mint(address(port), 1_000_000_000);
    }

    // Settles an epoch with an empty ledger root.
    function _settle(uint256 epochId, bytes32 root, uint256 gross) internal {
        port.submitEpoch(epochId, root, hex"", 0, gross, LedgerHeaders.empty());
    }

    function _deposited(address user) internal view returns (uint256 d) {
        (d,,,) = port.ledgerAccount(user);
    }

    // -------- Escrow --------------------------------------------------------

    function test_Deposit_PullsUSDCAndCreditsEscrow() public {
        vm.prank(agent1);
        usdc.approve(address(port), 10_000_000);

        vm.prank(agent1);
        port.depositUSDC(10_000_000);

        assertEq(_deposited(agent1), 10_000_000);
        assertEq(usdc.balanceOf(address(port)), 10_000_000);
    }

    /// Funding somebody else's escrow: the USDC leaves the payer, the balance
    /// lands on the beneficiary. This is the sponsored-agent case -- a dApp
    /// paying for its users, or a cold wallet topping up a hot agent key.
    function test_DepositFor_PaysFromSenderCreditsBeneficiary() public {
        uint256 payerBefore = usdc.balanceOf(agent1);

        vm.prank(agent1);
        usdc.approve(address(port), 10_000_000);

        vm.prank(agent1);
        port.depositUSDCFor(agent2, 10_000_000);

        assertEq(_deposited(agent2), 10_000_000, "beneficiary must be credited");
        assertEq(_deposited(agent1), 0, "the payer must NOT be credited");
        assertEq(usdc.balanceOf(agent1), payerBefore - 10_000_000, "USDC must come from the payer");
        assertEq(usdc.balanceOf(address(port)), 10_000_000);
    }

    /// Escrow is spendable only by whoever it belongs to, so funding a stranger
    /// gives the funder no claim on it. Without this the permissionless
    /// no-signature design would not be safe.
    function test_DepositFor_GivesThePayerNoClaimOnTheBalance() public {
        vm.prank(agent1);
        usdc.approve(address(port), 10_000_000);
        vm.prank(agent1);
        port.depositUSDCFor(agent2, 10_000_000);

        // agent1 funded it, but its own account holds nothing.
        assertEq(_deposited(agent1), 0);
        assertEq(_deposited(agent2), 10_000_000);
    }

    function test_DepositFor_RevertsOnZeroBeneficiary() public {
        vm.prank(agent1);
        usdc.approve(address(port), 1_000_000);
        vm.prank(agent1);
        vm.expectRevert(bytes("zero beneficiary"));
        port.depositUSDCFor(address(0), 1_000_000);
    }

    function test_Deposit_RevertsOnZero() public {
        vm.prank(agent1);
        vm.expectRevert(bytes("Invalid amount"));
        port.depositUSDC(0);
    }

    function test_Deposit_RevertsWhenUSDCNotSet() public {
        WSPaymentsHarness fresh = new WSPaymentsHarness();
        vm.prank(agent1);
        vm.expectRevert(bytes("USDC not set"));
        fresh.depositUSDC(1_000_000);
    }

    // -------- WebSocketFacet ------------------------------------------------

    function test_Blacklist_FlipsIsBlacklisted() public {
        assertFalse(port.isBlacklisted(agent1));
        port.blacklistWallet(agent1);
        assertTrue(port.isBlacklisted(agent1));
    }

    /// Talha 11-04 #12: a blacklisting can be undone, by the owner only.
    function test_Unblacklist_ClearsIt_OwnerOnly() public {
        port.blacklistWallet(agent1);
        vm.prank(agent1);
        vm.expectRevert("not the owner");
        port.unblacklistWallet(agent1);
        port.unblacklistWallet(agent1);
        assertFalse(port.isBlacklisted(agent1));
    }

    // -------- Settlement: Miner USDC is queued, not swapped (v2 H.5) --------
    //
    // The conversion, the B+1 allocation and the claims are covered against a
    // real diamond and a real Uniswap V3 pool in FlywheelDiamond.t.sol.

    function test_SubmitEpoch_RevertsOnDoubleSubmit() public {
        bytes32 root = keccak256("root");

        port.submitEpoch(1, root, hex"", 0, 100, LedgerHeaders.empty());

        vm.expectRevert(bytes("already settled"));
        port.submitEpoch(1, root, hex"", 0, 100, LedgerHeaders.empty());
    }

    // -------- Epoch block hash chain ----------------------------------------
    //
    // The preimage itself is pinned against Go in EpochBlockHash.t.sol. What
    // these two cover is the part only the real submitEpoch can show: that a
    // link is written per settled epoch, that it chains off the previous
    // SETTLED epoch rather than epochId - 1, and that the whole chain can be
    // rebuilt from the emitted events with no access to storage at all.

    function test_EpochChain_StartsAtGenesisAndLinksForward() public {
        assertEq(port.latestBlockHash(), LibEpochChain.GENESIS, "empty chain should read as genesis");
        assertEq(port.epochBlockHashOf(1), bytes32(0), "unsettled epoch has no block hash");

        bytes32 rootOne = keccak256("root-1");
        bytes32 first = _settleAndExpect(1, rootOne, 10_000_000, LibEpochChain.GENESIS);

        assertEq(port.epochBlockHashOf(1), first);
        assertEq(port.latestBlockHash(), first, "tip did not advance");

        bytes32 second = _settleAndExpect(2, keccak256("root-2"), 5_000_000, first);
        assertEq(port.latestBlockHash(), second);

        // Same epoch inputs under a different parent must hash differently, or
        // the parent is not actually committed to.
        assertTrue(
            second != LibEpochChain.blockHash(
                LibEpochChain.GENESIS, 2, keccak256("root-2"), 5_000_000, LedgerHeaders.hash(LedgerHeaders.empty())
            ),
            "parent hash is not committed to"
        );
    }

    /// Epochs settle as 1, 2, 5, 9 — the settled set is not contiguous on every
    /// diamond (audit MF-14) — and the chain is rebuilt from EpochBlockChained
    /// alone, which is what a second validator with no database would do.
    function test_EpochChain_ReproducibleFromEventsAlone() public {
        uint256[4] memory ids = [uint256(1), 2, 5, 9];

        vm.recordLogs();
        for (uint256 i = 0; i < ids.length; i++) {
            _settle(ids[i], keccak256(abi.encodePacked("root", ids[i])), 1_000_000);
        }
        Vm.Log[] memory logs = vm.getRecordedLogs();

        bytes32 topic = keccak256("EpochBlockChained(uint256,bytes32,bytes32,uint256)");
        bytes32 replayed = LibEpochChain.GENESIS;
        uint256 seen;

        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics.length < 2 || logs[i].topics[0] != topic) continue;
            (bytes32 parent, bytes32 blockHash, uint256 seq) =
                abi.decode(logs[i].data, (bytes32, bytes32, uint256));

            assertEq(uint256(logs[i].topics[1]), ids[seen], "epochs chained out of order");
            assertEq(parent, replayed, "event parent does not match the replayed tip");
            assertEq(port.epochBlockHashOf(ids[seen]), blockHash, "event disagrees with storage");
            // Ids jump 1, 2, 5, 9; the sequence must not.
            assertEq(seq, seen + 1, "state sequence skipped with the epoch ids");

            replayed = blockHash;
            seen++;
        }

        assertEq(seen, ids.length, "one EpochBlockChained per settled epoch");
        assertEq(port.latestBlockHash(), replayed, "replayed chain does not end on the stored tip");
    }

    /// Whitepaper v2 E.4: State_Sequence_new = State_Sequence_previous + 1.
    /// One transition per settled epoch, counting transitions rather than epoch
    /// ids — which is the whole reason it is not lastSettledEpoch.
    function test_EpochChain_StateSequenceAdvancesOncePerSettledEpoch() public {
        assertEq(port.stateSequence(), 0, "a diamond that has settled nothing is at sequence 0");

        _settle(1, keccak256("root-1"), 1_000_000);
        assertEq(port.stateSequence(), 1);

        // A gap in the epoch ids is not a gap in the sequence.
        _settle(7, keccak256("root-7"), 1_000_000);
        assertEq(port.stateSequence(), 2, "sequence followed the epoch id instead of counting");

        // Re-submitting a settled epoch reverts, so it cannot advance the
        // sequence either — the same finalized period is never applied twice.
        vm.expectRevert(bytes("already settled"));
        _settle(7, keccak256("root-7"), 1_000_000);
        assertEq(port.stateSequence(), 2, "a rejected submission moved the sequence");

        // nextEpochToSettle tracks ids and is deliberately ahead; the two must
        // not be used interchangeably.
        assertEq(port.nextEpochToSettle(), 8);
    }

    /// Settles `epochId` and asserts its block hash is the one the preimage
    /// predicts from `expectedParent`. Returns the hash so the caller can chain.
    function _settleAndExpect(uint256 epochId, bytes32 root, uint256 gross, bytes32 expectedParent)
        internal
        returns (bytes32)
    {
        _settle(epochId, root, gross);
        bytes32 want = LibEpochChain.blockHash(
            expectedParent, epochId, root, gross, LedgerHeaders.hash(LedgerHeaders.empty())
        );
        assertEq(port.epochBlockHashOf(epochId), want, "block hash does not match the preimage");
        return want;
    }

    // -------- Helpers -------------------------------------------------------

    function _deposit(address agent, uint256 amount) internal {
        vm.prank(agent);
        usdc.approve(address(port), amount);
        vm.prank(agent);
        port.depositUSDC(amount);
    }
}