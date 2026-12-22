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
import "../evm/test/SubnetTestApp.sol";

contract MockERC20E2E {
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

contract AgenticCommerceE2EHarness is LedgerFacet, JobFacet, SettlementFacet, TreasuryFacet, ValidatorRegistryFacet {
    using DiamondStorage for DiamondStorage.AppStorage;

    function __pendingJobUSDC() external view returns (uint256) {
        return LibRevenue.layout().pendingJobUSDC;
    }

    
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

    function __epochMerkleRoot(uint256 id) external view returns (bytes32) {
        return DiamondStorage.getStorage().epochMerkleRoot[id];
    }

    function __epochTotalUSDC(uint256 id) external view returns (uint256) {
        return LibEpochMeta.totalUSDC(id);
    }

}

/// A token whose transfer returns nothing (mainnet USDT's shape).
contract NoBoolToken {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
    }
}

contract AgenticCommerceE2E is Test {
    AgenticCommerceE2EHarness internal port;
    MockERC20E2E internal usdc;
    MockERC20E2E internal machina;

    address internal owner;
    address internal agent;
    address internal minerAddr;
    address internal treasury;
    address internal callbackAddr;

    function setUp() public {
        owner = address(this);
        agent = address(0xA1);
        minerAddr = address(0xB1);
        treasury = address(0xD1);
        callbackAddr = address(0xC1);

        port = new AgenticCommerceE2EHarness();
        usdc = new MockERC20E2E("USD Coin", "USDC");
        machina = new MockERC20E2E("Machina", "MACH");

        port.__setTokens(address(usdc), address(machina));
        port.__seedIntent("cancel_me");
        port.__seedIntent("chat");
        port.__seedIntent("chat_completion");
        port.__seedIntent("reward_test");
        port.__seedIntent("weather");
        port.__seedIntent("weather_check");
        port.__setBLSBypass(true);
        port.__setTreasury(payable(treasury));

        port.__setOwner(owner);
        port.setSettlementOracle(owner); // the owner no longer submits as itself

        port.__setJobBasePrice(1_000_000);

        usdc.mint(agent, 100_000_000);
        machina.mint(address(port), 100_000_000);
    }

    /// Audit D-C08: rescue moves a token whose transfer returns no bool.
    function test_E2E_RescueMovesATokenWithNoReturnValue() public {
        NoBoolToken t = new NoBoolToken();
        t.mint(address(port), 5);
        port.rescueERC20(address(t), address(0xBEEF), 5);
        assertEq(t.balanceOf(address(0xBEEF)), 5);
    }

    function test_E2E_CreateJob_TransitionToTerminal_Payments() public {
        _approve(agent, 10_000_000);

        OnChainData memory empty;
        vm.prank(agent);
        uint256 jobId = port.createJob(keccak256("weather_check"), empty, address(0));
        assertEq(jobId, 0);

        assertEq(usdc.balanceOf(agent), 99_000_000, "paid from the wallet");

        IERC8183Job.Job memory job = port.getJob(jobId);
        assertTrue(job.state == IERC8183Job.State.Funded, "job should be Funded");
        assertEq(job.budget, 1_000_000, "budget should equal base price");

        bytes32 outputHash = keccak256("weather_result_data");
        port.transitionToTerminal(jobId, outputHash, minerAddr, hex"", 0, empty);

        job = port.getJob(jobId);
        assertTrue(job.state == IERC8183Job.State.Terminal, "job should be Terminal");
        assertEq(port.getJobOutput(jobId), outputHash, "output hash should match");

        // No fee: the whole price joins the next activated ledger root's split.
        assertEq(job.protocolFee, 0, "no fee");
        assertEq(port.__pendingJobUSDC(), job.minerPayment, "the whole price waits for the period");
        port.submitEpoch(1, bytes32(0), hex"", 0, 0, LedgerHeaders.empty());
        assertEq(port.__pendingJobUSDC(), 0, "folded once");
    }

    function test_E2E_JobWithCallback() public {
        _approve(agent, 10_000_000);

        SubnetTestApp callbackContract = new SubnetTestApp();

        OnChainData memory empty;
        vm.prank(agent);
        uint256 jobId = port.createJob(keccak256("chat_completion"), empty, address(callbackContract));

        bytes32 outputHash = keccak256("chat_result");
        port.transitionToTerminal(jobId, outputHash, minerAddr, hex"", 0, empty);

        IERC8183Job.Job memory job = port.getJob(jobId);
        assertTrue(job.state == IERC8183Job.State.Terminal);
        assertEq(callbackContract.lastId(), jobId);
        assertTrue(callbackContract.lastSuccess());

        console.log("=== E2E CALLBACK PASSED ===");
    }

    function test_E2E_MultipleJobs_EpochSubmission() public {
        _approve(agent, 50_000_000);

        OnChainData memory empty;
        vm.prank(agent);
        uint256 job0 = port.createJob(keccak256("weather"), empty, address(0));
        vm.prank(agent);
        uint256 job1 = port.createJob(keccak256("chat"), empty, address(0));

        uint256 totalUsdcSpent = 100_000_000 - usdc.balanceOf(agent);
        assertGt(totalUsdcSpent, 0);

        port.transitionToTerminal(job0, keccak256("out1"), minerAddr, hex"", 0, empty);
        port.transitionToTerminal(job1, keccak256("out2"), minerAddr, hex"", 0, empty);

        IERC8183Job.Job memory j0 = port.getJob(job0);
        IERC8183Job.Job memory j1 = port.getJob(job1);
        assertTrue(j0.state == IERC8183Job.State.Terminal);
        assertTrue(j1.state == IERC8183Job.State.Terminal);

        bytes32 merkleRoot = _hashPair(_leaf(uint256(3), 500_000), keccak256("pad"));

        port.submitEpoch(1, merkleRoot, hex"", 0, totalUsdcSpent, LedgerHeaders.empty());

        assertTrue(port.__epochSettled(1), "epoch 1 should be settled");
        assertEq(port.__epochMerkleRoot(1), merkleRoot, "merkle root should match");
        assertEq(port.__epochTotalUSDC(1), totalUsdcSpent, "total USDC should match");

        console.log("=== E2E EPOCH SUBMISSION PASSED ===");
    }

    function test_E2E_CancelJob_Refund() public {
        _approve(agent, 10_000_000);

        OnChainData memory empty;
        vm.prank(agent);
        uint256 jobId = port.createJob(keccak256("cancel_me"), empty, address(0));

        assertEq(usdc.balanceOf(agent), 99_000_000);

        vm.warp(block.timestamp + 1 hours); // the cancel lock (audit F-02)

        vm.prank(agent);
        port.cancelJob(jobId);

        IERC8183Job.Job memory job = port.getJob(jobId);
        assertTrue(job.state == IERC8183Job.State.Cancelled);
        (uint256 deposited,,,) = port.ledgerAccount(agent);
        assertEq(deposited, 1_000_000, "refunded in full, to the ledger");

        console.log("=== E2E CANCEL REFUND PASSED ===");
    }

    /// The split and the claims are covered in UsdcRevenue.t.sol.
    function test_E2E_EpochRecordsCollectedUSDC() public {
        _approve(agent, 11_000_000);
        vm.prank(agent);
        port.depositUSDC(10_000_000);

        OnChainData memory empty;
        vm.prank(agent);
        port.createJob(keccak256("reward_test"), empty, address(0));

        port.transitionToTerminal(0, keccak256("output"), minerAddr, hex"", 0, empty);

        // The root charges the agent's escrow; the job's price is folded on top.
        port.submitEpoch(1, keccak256("psr"), hex"", 0, 500_000, LedgerHeaders.oneLeaf(agent, 510_204, 0));
        assertTrue(port.__epochSettled(1));
        assertEq(port.epochNetUSDC(1), 510_204, "what was collected, with no fee off the top");
    }

    // -------- Helpers -------------------------------------------------------

    /// Jobs are paid from the wallet.
    function _approve(address addr, uint256 amount) internal {
        vm.prank(addr);
        usdc.approve(address(port), amount);
    }

    function _leaf(uint256 registrationId, uint256 amount) internal pure returns (bytes32) {
        bytes memory amt = new bytes(8);
        for (uint256 i = 0; i < 8; i++) {
            amt[7 - i] = bytes1(uint8(amount >> (i * 8)));
        }
        return keccak256(abi.encodePacked(registrationId, amt));
    }

    function _hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }
}