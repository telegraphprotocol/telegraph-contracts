// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../evm/libraries/LibEpochMeta.sol";
import "forge-std/Test.sol";
import "../evm/facets/LedgerFacet.sol";
import "./LedgerHeaders.sol";
import "../evm/facets/JobFacet.sol";
import "../evm/facets/SettlementFacet.sol";
import "../evm/facets/TreasuryFacet.sol";
import "../evm/facets/ValidatorRegistryFacet.sol";
import "../evm/libraries/DiamondStorage.sol";
import "../evm/libraries/LibDiamond.sol";
import "../evm/interfaces/OnChainData.sol";

contract MockERC20AC {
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

contract AgenticCommerceHarness is LedgerFacet, JobFacet, SettlementFacet, TreasuryFacet, ValidatorRegistryFacet {
    using DiamondStorage for DiamondStorage.AppStorage;

    /// createJob takes only canonical intents.
    function __seedIntent(string calldata intent) external {
        DiamondStorage.getStorage().isCanonicalIntentSet[keccak256(bytes(intent))] = true;
    }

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

    function __setJobBasePrice(uint256 price) external {
        DiamondStorage.getStorage().jobBasePrice = price;
    }

    function __epochSettled(uint256 id) external view returns (bool) {
        return LibEpochMeta.settled(id);
    }

    function __withdrawn(bytes32 minerKey) external view returns (uint256) {
        return DiamondStorage.getStorage().withdrawnAmount[minerKey];
    }
}

contract AgenticCommerceTest is Test {
    AgenticCommerceHarness internal port;
    MockERC20AC internal usdc;
    MockERC20AC internal machina;

    address internal owner;
    address internal agent;
    address internal minerAddr;
    address internal callbackAddr;

    /// @dev Empty OnChainData response payload for transitionToTerminal calls.
    function _emptyOCD() internal pure returns (OnChainData memory r) {}

    function setUp() public {
        owner = address(this);
        agent = address(0xA1);
        minerAddr = address(0xB1);
        callbackAddr = address(0xC1);

        port = new AgenticCommerceHarness();
        usdc = new MockERC20AC("USD Coin", "USDC");
        machina = new MockERC20AC("Machina", "MAC");

        port.__setTokens(address(usdc), address(machina));
        port.__seedIntent("a");
        port.__seedIntent("b");
        port.__seedIntent("dev_test");
        port.__seedIntent("test");
        port.__seedIntent("test_intent");
        port.__seedIntent("weather_check");
        port.__setBLSBypass(true);
        port.__setTreasury(payable(owner));

        port.__setOwner(owner);
        port.setSettlementOracle(owner); // the owner no longer submits as itself

        port.__setJobBasePrice(1_000_000);

        usdc.mint(agent, 100_000_000);
        machina.mint(address(port), 100_000_000);
    }

    function test_CreateJob_PaysFromTheWallet() public {
        _approve(agent, 10_000_000);

        OnChainData memory empty;
        vm.prank(agent);
        uint256 jobId = port.createJob(keccak256("weather_check"), empty, address(0));

        assertEq(jobId, 0);
        assertEq(usdc.balanceOf(agent), 99_000_000);
    }

    /// D-C07: createJobCapped refuses a price above the agent's limit. The
    /// price is set when the transaction runs, and can rise after the quote.
    function test_CreateJobCapped_RefusesAPriceAboveTheLimit() public {
        _approve(agent, 10_000_000);
        OnChainData memory empty;
        port.__setJobBasePrice(2_000_000); // rose after the agent's 1 USDC quote
        vm.prank(agent);
        vm.expectRevert(bytes("job price above maxBudget"));
        port.createJobCapped(keccak256("weather_check"), empty, address(0), 1_000_000);

        vm.prank(agent);
        port.createJobCapped(keccak256("weather_check"), empty, address(0), 2_000_000);
        assertEq(usdc.balanceOf(agent), 98_000_000, "charged the price, within the limit");
    }

    function test_CancelJob_RefundsToTheLedger() public {
        _approve(agent, 10_000_000);

        OnChainData memory empty;
        vm.prank(agent);
        uint256 jobId = port.createJob(keccak256("weather_check"), empty, address(0));

        assertEq(usdc.balanceOf(agent), 99_000_000);

        vm.warp(block.timestamp + 1 hours); // the cancel lock (audit F-02)

        vm.prank(agent);
        port.cancelJob(jobId);

        // Refunded in full, as a ledger deposit: no fee on a cancelled job.
        (uint256 deposited,,,) = port.ledgerAccount(agent);
        assertEq(deposited, 1_000_000);
        assertEq(port.protocolFeesOwed(), 0);
    }

    function test_EpochSettlement_WithResolvedJob() public {
        _approve(agent, 10_000_000);

        OnChainData memory empty;
        vm.prank(agent);
        port.createJob(keccak256("weather_check"), empty, address(0));

        // Build merkle root for claim
        bytes32 leafMiner = _leaf(bytes("minerB1"), 500_000);
        bytes32 root = _hashPair(leafMiner, keccak256("pad"));

        // Bypass is on (see __setBLSBypass in setUp), so the bitmap value is
        // irrelevant. The job was paid from the wallet: the ledger root is empty.
        port.submitEpoch(1, root, hex"", 0, 1_000_000, LedgerHeaders.empty());

        assertTrue(port.__epochSettled(1));

        // Job resolved separately via transitionToTerminal (dev mode: no BLS key, empty sig)
        port.transitionToTerminal(0, keccak256("output"), minerAddr, hex"", 0, _emptyOCD());

        IERC8183Job.Job memory j = port.getJob(0);
        assertTrue(j.state == IERC8183Job.State.Terminal);
    }

    function test_GetJob_ReturnsJobData() public {
        _approve(agent, 10_000_000);

        OnChainData memory empty;
        vm.prank(agent);
        port.createJob(keccak256("test_intent"), empty, address(0));

        IERC8183Job.Job memory j = port.getJob(0);
        assertEq(j.agent, agent);
        assertTrue(j.state == IERC8183Job.State.Funded);
        assertEq(j.budget, 1_000_000);
    }

    function test_JobCountIncrements() public {
        _approve(agent, 100_000_000);

        OnChainData memory empty;
        vm.prank(agent);
        port.createJob(keccak256("a"), empty, address(0));
        vm.prank(agent);
        port.createJob(keccak256("b"), empty, address(0));

        assertEq(port.jobCount(), 2);
    }

    function test_TransitionToTerminal_DevModeNoBLS() public {
        _approve(agent, 10_000_000);

        OnChainData memory empty;
        vm.prank(agent);
        port.createJob(keccak256("dev_test"), empty, address(0));

        // BLS key not set (dev mode): empty signature and zero salt should work
        port.transitionToTerminal(0, keccak256("output"), minerAddr, hex"", 0, _emptyOCD());

        IERC8183Job.Job memory j = port.getJob(0);
        assertTrue(j.state == IERC8183Job.State.Terminal);
        assertEq(port.getJobOutput(0), keccak256("output"));
    }

    function test_TransitionToTerminal_RevertsIfJobNotFunded() public {
        _approve(agent, 10_000_000);

        OnChainData memory empty;
        vm.prank(agent);
        uint256 jobId = port.createJob(keccak256("test"), empty, address(0));

        // Cancel the job first
        vm.warp(block.timestamp + 1 hours); // the cancel lock (audit F-02)
        vm.prank(agent);
        port.cancelJob(jobId);

        // Now transitioning to terminal should fail
        vm.expectRevert(bytes("job not fundable"));
        port.transitionToTerminal(jobId, keccak256("output"), minerAddr, hex"", 0, _emptyOCD());
    }

    /// A job id never created reads as Funded (the enum's zero value). Resolving
    /// it must fail: it would announce a phantom JobTerminal and pre-set the
    /// output of the job that id is later given to.
    function test_TransitionToTerminal_RevertsForAJobNeverCreated() public {
        vm.expectRevert(bytes("no such job"));
        port.transitionToTerminal(999, keccak256("output"), minerAddr, hex"", 0, _emptyOCD());
    }

    // -------- Helpers -------------------------------------------------------

    /// Jobs are paid from the wallet.
    function _approve(address addr, uint256 amount) internal {
        vm.prank(addr);
        usdc.approve(address(port), amount);
    }

    function _leaf(bytes memory minerId, uint256 amount) internal pure returns (bytes32) {
        bytes memory amt = new bytes(8);
        for (uint256 i = 0; i < 8; i++) {
            amt[7 - i] = bytes1(uint8(amount >> (i * 8)));
        }
        return keccak256(abi.encodePacked(minerId, amt));
    }

    function _hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }
}