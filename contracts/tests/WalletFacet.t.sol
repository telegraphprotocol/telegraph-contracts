// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "../evm/facets/WalletFacet.sol";
import "../evm/facets/CrossChainFacet.sol";
import "../evm/facets/AdminFacet.sol";
import "../evm/libraries/DiamondStorage.sol";
import "../evm/libraries/LibDiamond.sol";
import "../evm/test/SimpleERC20.sol";

contract MockUSDC {
    string public name = "USD Coin";
    string public symbol = "USDC";
    uint8 public constant decimals = 6;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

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

contract WalletHarness is WalletFacet, AdminFacet, CrossChainFacet {
    using DiamondStorage for DiamondStorage.AppStorage;

    function __setTokens(address usdc, address machina) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        ds.usdcToken = usdc;
        ds.machinaToken = machina;
    }

    function __setSlippage(uint256 bps) external {
        DiamondStorage.getStorage().swapSlippageBPS = bps;
    }

    function __setGasUsdcRate(uint256 rate) external {
        DiamondStorage.getStorage().gasUsdcRate = rate;
    }

    function __setGasSubsidyPool(uint256 amount) external {
        DiamondStorage.getStorage().gasSubsidyPool = amount;
    }

    function __setGasReserve(address user, uint256 amount) external {
        DiamondStorage.getStorage().gasReserve[user] = amount;
    }

    function __gasUsdcRate() external view returns (uint256) {
        return DiamondStorage.getStorage().gasUsdcRate;
    }

    function __setOwner(address o) external {
        LibDiamond.setContractOwner(o);
    }

    function __setSettlementOracle(address o) external {
        DiamondStorage.getStorage().settlementOracle = o;
    }

    function __gasReserveBalance(address user) external view returns (uint256) {
        return DiamondStorage.getStorage().gasReserve[user];
    }

    function __gasSubsidyPool() external view returns (uint256) {
        return DiamondStorage.getStorage().gasSubsidyPool;
    }

    function __setSigners(address[] memory signers, string[] memory domains, string[] memory monikers) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        for (uint256 i = 0; i < signers.length; i++) {
            ds.isValidSigner[signers[i]] = true;
            ds.signersArr.push(signers[i]);
            ds.signers[signers[i]] = DiamondStorage.Signer({
                domain: domains[i],
                moniker: monikers[i],
                signerTime: block.timestamp
            });
        }
        ds.nodeStartTime = block.timestamp;
    }

    function __setDistribution(address dist) external {
        DiamondStorage.getStorage().distributionContract = dist;
    }

    function __setMainnet(string memory chain, bool val) external {
        DiamondStorage.getStorage().isMainnet[chain] = val;
    }

    function __subnetRequestIndex() external view returns (uint256) {
        return DiamondStorage.getStorage().subnetRequestIndex;
    }

    function __setProcessedRequest(uint256 id) external {
        DiamondStorage.getStorage().processedSubnetRequests[id] = true;
    }
}

contract WalletFacetTest is Test {
    WalletHarness internal port;
    MockUSDC internal usdc;
    SimpleERC20 internal machina;

    address internal owner;
    address internal user1;
    address internal user2;
    address internal node;
    address internal callback;

    uint256 constant USDC_PER_ETH = 2000;

    function setUp() public {
        owner = address(this);
        user1 = makeAddr("user1");
        user2 = makeAddr("user2");
        node = makeAddr("node");
        callback = makeAddr("callback");

        port = new WalletHarness();
        usdc = new MockUSDC();
        machina = new SimpleERC20("Stake", "STK", 18);

        port.__setTokens(address(usdc), address(machina));

        port.__setOwner(owner);


        usdc.mint(user1, 100_000_000_000);
        usdc.mint(user2, 100_000_000_000);

        port.__setSlippage(500);
        port.__setGasUsdcRate(USDC_PER_ETH * 1e6);
    }

    // ─── gasReserveBalance ─────────────────────────────────────────────

    function test_GasReserveBalance_ReturnsZeroInitially() public view {
        assertEq(port.gasReserveBalance(user1), 0);
    }

    // ─── fundGasSubsidyPool ────────────────────────────────────────────

    function test_FundGasSubsidyPool_AcceptsETH() public {
        uint256 balBefore = port.__gasSubsidyPool();
        (bool ok,) = address(port).call{value: 1 ether}("");
        assertTrue(ok);
        assertEq(port.gasSubsidyPoolBalance() - balBefore, 1 ether);
    }

    function test_FundGasSubsidyPool_MultipleDeposits() public {
        (bool ok1,) = address(port).call{value: 1 ether}("");
        assertTrue(ok1);
        (bool ok2,) = address(port).call{value: 2 ether}("");
        assertTrue(ok2);
        assertEq(port.gasSubsidyPoolBalance(), 3 ether);
    }

    // ─── reimburseFromSubsidy ──────────────────────────────────────────

    function test_ReimburseFromSubsidy_TransfersETH() public {
        vm.deal(address(port), 2 ether);
        port.__setGasSubsidyPool(2 ether);
        port.__setSettlementOracle(node);

        uint256 nodeBalBefore = node.balance;

        vm.prank(owner);
        port.reimburseFromSubsidy(payable(node), 0.5 ether);

        assertEq(node.balance - nodeBalBefore, 0.5 ether);
        assertEq(port.__gasSubsidyPool(), 1.5 ether);
    }

    function test_ReimburseFromSubsidy_RevertsIfNotOwner() public {
        DiamondStorage.getStorage().gasSubsidyPool = 1 ether;
        vm.prank(user1);
        vm.expectRevert(bytes("not the owner"));
        port.reimburseFromSubsidy(payable(node), 0.1 ether);
    }

    /// The pool pays only the node key: the owner cannot send it anywhere else.
    function test_ReimburseFromSubsidy_OnlyToTheNodeKey() public {
        vm.deal(address(port), 2 ether);
        port.__setGasSubsidyPool(2 ether);
        port.__setSettlementOracle(node);
        vm.prank(owner);
        vm.expectRevert(bytes("not the node key"));
        port.reimburseFromSubsidy(payable(user1), 0.5 ether);
        vm.prank(owner);
        vm.expectRevert(bytes("not the node key"));
        port.reimburseFromSubsidy(payable(owner), 0.5 ether);
        assertEq(port.__gasSubsidyPool(), 2 ether);
    }

    /// With no node key set, nothing leaves the pool (not even to address(0)).
    function test_ReimburseFromSubsidy_NoNodeKeyNoPayout() public {
        vm.deal(address(port), 2 ether);
        port.__setGasSubsidyPool(2 ether);
        vm.prank(owner);
        vm.expectRevert(bytes("not the node key"));
        port.reimburseFromSubsidy(payable(address(0)), 0.5 ether);
    }

    // ─── setGasUsdcRate ────────────────────────────────────────────────

    function test_SetGasUsdcRate_SetsRate() public {
        vm.prank(owner);
        port.setGasUsdcRate(5000 * 1e6);
        assertEq(port.__gasUsdcRate(), 5000 * 1e6);
    }

    function test_SetGasUsdcRate_RevertsIfNotOwner() public {
        vm.prank(user1);
        vm.expectRevert(bytes("not the owner"));
        port.setGasUsdcRate(1000 * 1e6);
    }

    // ─── receive() ────────────────────────────────────────────────────

    function test_ReceiveCreditsGasSubsidyPool() public {
        (bool ok,) = address(port).call{value: 0.5 ether}("");
        assertTrue(ok);
        assertEq(port.__gasSubsidyPool(), 0.5 ether);
    }

    // ─── reimburseGas (Path B: subsidy ETH) ───────────────────────────

    function test_ReimburseGas_PathB_SubsidyETH() public {
        vm.deal(address(port), 2 ether);
        port.__setGasSubsidyPool(2 ether);

        uint256 nodeBalBefore = node.balance;

        vm.prank(address(port));
        port.reimburseGas(user1, payable(node), 0.1 ether);

        assertEq(node.balance - nodeBalBefore, 0.1 ether);
        assertEq(port.__gasSubsidyPool(), 1.9 ether);
    }

    // ─── reimburseGas (Path A: USDC→MACHINA swap) ─────────────────────

    // ─── reimburseGas (no coverage — node absorbs) ────────────────────

    function test_ReimburseGas_NoCoverage_DoesNotRevert() public {
        port.__setGasSubsidyPool(0);
        port.__setGasReserve(user1, 0);
        port.__setGasUsdcRate(0);

        uint256 nodeBalBefore = node.balance;

        vm.prank(address(port));
        port.reimburseGas(user1, payable(node), 0.1 ether);

        assertEq(node.balance, nodeBalBefore);
        assertEq(port.__gasSubsidyPool(), 0);
        assertEq(port.__gasReserveBalance(user1), 0);
    }

    // ─── reimburseGas (reverts from external caller) ──────────────────

    function test_ReimburseGas_RevertsFromExternal() public {
        vm.prank(user1);
        vm.expectRevert(bytes("internal only"));
        port.reimburseGas(user1, payable(node), 0.1 ether);
    }
}