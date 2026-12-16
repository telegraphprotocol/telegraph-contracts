// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "../evm/PortToken.sol";

// Import events from IERC20 interface
interface IERC20Events {
    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);
}

// Test wrapper that extends ERC20 to expose internal functions for testing
contract TestERC20 is ERC20 {
    constructor(string memory name_, string memory symbol_) ERC20(name_, symbol_) {}
    
    // Expose _mint for testing
    function mint(address to, uint256 amount) public {
        _mint(to, amount);
    }
    
    // Expose _burn for testing
    function burn(address from, uint256 amount) public {
        _burn(from, amount);
    }
    
    // Expose _transfer for direct testing
    function transferInternal(address sender, address recipient, uint256 amount) public {
        _transfer(sender, recipient, amount);
    }
}

contract PortTokenTest is Test, IERC20Events {
    TestERC20 public token;
    
    address public owner;
    address public user1;
    address public user2;
    address public spender;
    address public zeroAddress;
    
    string constant TOKEN_NAME = "TestToken";
    string constant TOKEN_SYMBOL = "TEST";
    uint8 constant DECIMALS = 18;
    uint256 constant INITIAL_SUPPLY = 1000 * 10**18;
    
    function setUp() public {
        owner = address(this);
        user1 = address(0x1);
        user2 = address(0x2);
        spender = address(0x3);
        zeroAddress = address(0);
        
        token = new TestERC20(TOKEN_NAME, TOKEN_SYMBOL);
    }
    
    // ============ Constructor Tests ============
    
    /// @notice Test: Token name is set correctly
    function testTokenName() public view {
        assertEq(token.name(), TOKEN_NAME, "Token name should match");
    }
    
    /// @notice Test: Token symbol is set correctly
    function testTokenSymbol() public view {
        assertEq(token.symbol(), TOKEN_SYMBOL, "Token symbol should match");
    }
    
    /// @notice Test: Token decimals is 18
    function testTokenDecimals() public view {
        assertEq(token.decimals(), DECIMALS, "Token decimals should be 18");
    }
    
    /// @notice Test: Initial total supply is zero
    function testInitialTotalSupply() public view {
        assertEq(token.totalSupply(), 0, "Initial total supply should be 0");
    }
    
    /// @notice Test: Initial balance is zero
    function testInitialBalance() public view {
        assertEq(token.balanceOf(user1), 0, "Initial balance should be 0");
    }
    
    // ============ Mint Tests ============
    
    /// @notice Test: Mint tokens to address
    function testMint() public {
        token.mint(user1, INITIAL_SUPPLY);
        
        assertEq(token.totalSupply(), INITIAL_SUPPLY, "Total supply should increase");
        assertEq(token.balanceOf(user1), INITIAL_SUPPLY, "User1 balance should increase");
    }
    
    /// @notice Test: Mint to zero address should fail
    function testMintToZeroAddress() public {
        vm.expectRevert("ERC20: mint to the zero address");
        token.mint(zeroAddress, INITIAL_SUPPLY);
    }
    
    /// @notice Test: Multiple mints accumulate
    function testMultipleMints() public {
        uint256 amount1 = 100 * 10**18;
        uint256 amount2 = 200 * 10**18;
        
        token.mint(user1, amount1);
        token.mint(user1, amount2);
        
        assertEq(token.totalSupply(), amount1 + amount2, "Total supply should be sum");
        assertEq(token.balanceOf(user1), amount1 + amount2, "Balance should be sum");
    }
    
    /// @notice Test: Mint emits Transfer event
    function testMintEmitsTransfer() public {
        // Check that Transfer event is emitted from token contract
        // We check only the data (amount), not the addresses since they come from token contract
        vm.expectEmit(false, false, false, true);
        emit Transfer(address(0), address(0), INITIAL_SUPPLY);
        
        token.mint(user1, INITIAL_SUPPLY);
        
        // Verify the transfer happened
        assertEq(token.balanceOf(user1), INITIAL_SUPPLY, "Balance should be updated");
    }
    
    // ============ Burn Tests ============
    
    /// @notice Test: Burn tokens
    function testBurn() public {
        token.mint(user1, INITIAL_SUPPLY);
        
        uint256 burnAmount = 100 * 10**18;
        vm.prank(user1);
        token.burn(user1, burnAmount);
        
        assertEq(token.totalSupply(), INITIAL_SUPPLY - burnAmount, "Total supply should decrease");
        assertEq(token.balanceOf(user1), INITIAL_SUPPLY - burnAmount, "Balance should decrease");
    }
    
    /// @notice Test: Burn from zero address should fail
    function testBurnFromZeroAddress() public {
        vm.expectRevert("ERC20: burn from the zero address");
        token.burn(zeroAddress, 100);
    }
    
    /// @notice Test: Burn more than balance should fail
    function testBurnExceedsBalance() public {
        token.mint(user1, 100 * 10**18);
        
        vm.prank(user1);
        vm.expectRevert("ERC20: burn amount exceeds balance");
        token.burn(user1, 200 * 10**18);
    }
    
    /// @notice Test: Burn emits Transfer event
    function testBurnEmitsTransfer() public {
        token.mint(user1, INITIAL_SUPPLY);
        uint256 burnAmount = 100 * 10**18;
        
        vm.expectEmit(true, true, false, true);
        emit Transfer(user1, zeroAddress, burnAmount);
        
        vm.prank(user1);
        token.burn(user1, burnAmount);
    }
    
    // ============ Transfer Tests ============
    
    /// @notice Test: Transfer tokens
    function testTransfer() public {
        token.mint(owner, INITIAL_SUPPLY);
        
        uint256 transferAmount = 100 * 10**18;
        token.transfer(user1, transferAmount);
        
        assertEq(token.balanceOf(owner), INITIAL_SUPPLY - transferAmount, "Owner balance should decrease");
        assertEq(token.balanceOf(user1), transferAmount, "User1 balance should increase");
    }
    
    /// @notice Test: Transfer to zero address should fail
    function testTransferToZeroAddress() public {
        token.mint(owner, INITIAL_SUPPLY);
        
        vm.expectRevert("ERC20: transfer to the zero address");
        token.transfer(zeroAddress, 100 * 10**18);
    }
    
    /// @notice Test: Transfer from zero address should fail
    function testTransferFromZeroAddress() public {
        vm.expectRevert("ERC20: transfer from the zero address");
        token.transferInternal(zeroAddress, user1, 100 * 10**18);
    }
    
    /// @notice Test: Transfer more than balance should fail
    function testTransferExceedsBalance() public {
        token.mint(owner, 100 * 10**18);
        
        vm.expectRevert("ERC20: transfer amount exceeds balance");
        token.transfer(user1, 200 * 10**18);
    }
    
    /// @notice Test: Transfer emits Transfer event
    function testTransferEmitsEvent() public {
        token.mint(owner, INITIAL_SUPPLY);
        uint256 transferAmount = 100 * 10**18;
        
        vm.expectEmit(true, true, false, true);
        emit Transfer(owner, user1, transferAmount);
        
        token.transfer(user1, transferAmount);
    }
    
    /// @notice Test: Transfer zero amount
    function testTransferZeroAmount() public {
        token.mint(owner, INITIAL_SUPPLY);
        
        token.transfer(user1, 0);
        
        assertEq(token.balanceOf(owner), INITIAL_SUPPLY, "Owner balance unchanged");
        assertEq(token.balanceOf(user1), 0, "User1 balance unchanged");
    }
    
    // ============ Approve Tests ============
    
    /// @notice Test: Approve spender
    function testApprove() public {
        token.mint(owner, INITIAL_SUPPLY);
        uint256 allowance = 100 * 10**18;
        
        token.approve(spender, allowance);
        
        assertEq(token.allowance(owner, spender), allowance, "Allowance should be set");
    }
    
    /// @notice Test: Approve zero address should fail
    function testApproveZeroAddress() public {
        token.mint(owner, INITIAL_SUPPLY);
        
        vm.expectRevert("ERC20: approve to the zero address");
        token.approve(zeroAddress, 100 * 10**18);
    }
    
    /// @notice Test: Approve emits Approval event
    function testApproveEmitsEvent() public {
        token.mint(owner, INITIAL_SUPPLY);
        uint256 allowance = 100 * 10**18;
        
        vm.expectEmit(true, true, false, true);
        emit Approval(owner, spender, allowance);
        
        token.approve(spender, allowance);
    }
    
    /// @notice Test: Approve can be updated
    function testApproveUpdate() public {
        token.mint(owner, INITIAL_SUPPLY);
        
        token.approve(spender, 100 * 10**18);
        assertEq(token.allowance(owner, spender), 100 * 10**18, "First allowance");
        
        token.approve(spender, 200 * 10**18);
        assertEq(token.allowance(owner, spender), 200 * 10**18, "Updated allowance");
    }
    
    // ============ TransferFrom Tests ============
    
    /// @notice Test: TransferFrom with allowance
    function testTransferFrom() public {
        token.mint(owner, INITIAL_SUPPLY);
        uint256 allowance = 100 * 10**18;
        uint256 transferAmount = 50 * 10**18;
        
        token.approve(spender, allowance);
        
        vm.prank(spender);
        token.transferFrom(owner, user1, transferAmount);
        
        assertEq(token.balanceOf(owner), INITIAL_SUPPLY - transferAmount, "Owner balance decreased");
        assertEq(token.balanceOf(user1), transferAmount, "User1 balance increased");
        assertEq(token.allowance(owner, spender), allowance - transferAmount, "Allowance decreased");
    }
    
    /// @notice Test: TransferFrom exceeds allowance should fail
    function testTransferFromExceedsAllowance() public {
        token.mint(owner, INITIAL_SUPPLY);
        token.approve(spender, 100 * 10**18);
        
        vm.prank(spender);
        vm.expectRevert("ERC20: transfer amount exceeds allowance");
        token.transferFrom(owner, user1, 200 * 10**18);
    }
    
    /// @notice Test: TransferFrom exceeds balance should fail
    function testTransferFromExceedsBalance() public {
        token.mint(owner, 100 * 10**18);
        token.approve(spender, 200 * 10**18);
        
        vm.prank(spender);
        vm.expectRevert("ERC20: transfer amount exceeds balance");
        token.transferFrom(owner, user1, 200 * 10**18);
    }
    
    /// @notice Test: TransferFrom without allowance should fail
    function testTransferFromNoAllowance() public {
        token.mint(owner, INITIAL_SUPPLY);
        
        vm.prank(spender);
        vm.expectRevert("ERC20: transfer amount exceeds allowance");
        token.transferFrom(owner, user1, 100 * 10**18);
    }
    
    /// @notice Test: TransferFrom to zero address should fail
    function testTransferFromToZeroAddress() public {
        token.mint(owner, INITIAL_SUPPLY);
        token.approve(spender, 100 * 10**18);
        
        vm.prank(spender);
        vm.expectRevert("ERC20: transfer to the zero address");
        token.transferFrom(owner, zeroAddress, 100 * 10**18);
    }
    
    /// @notice Test: TransferFrom emits Transfer event
    function testTransferFromEmitsTransfer() public {
        token.mint(owner, INITIAL_SUPPLY);
        uint256 transferAmount = 100 * 10**18;
        token.approve(spender, transferAmount);
        
        vm.expectEmit(true, true, false, true);
        emit Transfer(owner, user1, transferAmount);
        
        vm.prank(spender);
        token.transferFrom(owner, user1, transferAmount);
    }
    
    /// @notice Test: TransferFrom emits Approval event
    function testTransferFromEmitsApproval() public {
        token.mint(owner, INITIAL_SUPPLY);
        uint256 allowance = 100 * 10**18;
        uint256 transferAmount = 50 * 10**18;
        token.approve(spender, allowance);
        
        vm.expectEmit(true, true, false, true);
        emit Approval(owner, spender, allowance - transferAmount);
        
        vm.prank(spender);
        token.transferFrom(owner, user1, transferAmount);
    }
    
    // ============ IncreaseAllowance Tests ============
    
    /// @notice Test: Increase allowance
    function testIncreaseAllowance() public {
        token.mint(owner, INITIAL_SUPPLY);
        token.approve(spender, 100 * 10**18);
        
        token.increaseAllowance(spender, 50 * 10**18);
        
        assertEq(token.allowance(owner, spender), 150 * 10**18, "Allowance should increase");
    }
    
    /// @notice Test: Increase allowance from zero
    function testIncreaseAllowanceFromZero() public {
        token.mint(owner, INITIAL_SUPPLY);
        
        token.increaseAllowance(spender, 100 * 10**18);
        
        assertEq(token.allowance(owner, spender), 100 * 10**18, "Allowance should be set");
    }
    
    /// @notice Test: Increase allowance to zero address should fail
    function testIncreaseAllowanceZeroAddress() public {
        token.mint(owner, INITIAL_SUPPLY);
        
        vm.expectRevert("ERC20: approve to the zero address");
        token.increaseAllowance(zeroAddress, 100 * 10**18);
    }
    
    /// @notice Test: Increase allowance emits Approval event
    function testIncreaseAllowanceEmitsEvent() public {
        token.mint(owner, INITIAL_SUPPLY);
        token.approve(spender, 100 * 10**18);
        uint256 increase = 50 * 10**18;
        
        vm.expectEmit(true, true, false, true);
        emit Approval(owner, spender, 150 * 10**18);
        
        token.increaseAllowance(spender, increase);
    }
    
    // ============ DecreaseAllowance Tests ============
    
    /// @notice Test: Decrease allowance
    function testDecreaseAllowance() public {
        token.mint(owner, INITIAL_SUPPLY);
        token.approve(spender, 100 * 10**18);
        
        token.decreaseAllowance(spender, 50 * 10**18);
        
        assertEq(token.allowance(owner, spender), 50 * 10**18, "Allowance should decrease");
    }
    
    /// @notice Test: Decrease allowance to zero
    function testDecreaseAllowanceToZero() public {
        token.mint(owner, INITIAL_SUPPLY);
        token.approve(spender, 100 * 10**18);
        
        token.decreaseAllowance(spender, 100 * 10**18);
        
        assertEq(token.allowance(owner, spender), 0, "Allowance should be zero");
    }
    
    /// @notice Test: Decrease allowance below zero should fail
    function testDecreaseAllowanceBelowZero() public {
        token.mint(owner, INITIAL_SUPPLY);
        token.approve(spender, 100 * 10**18);
        
        vm.expectRevert("ERC20: decreased allowance below zero");
        token.decreaseAllowance(spender, 150 * 10**18);
    }
    
    /// @notice Test: Decrease allowance to zero address should fail
    function testDecreaseAllowanceZeroAddress() public {
        token.mint(owner, INITIAL_SUPPLY);
        
        // decreaseAllowance first subtracts from allowance, then calls _approve
        // When spender is zero address and no allowance exists, it fails on subtraction
        // with "ERC20: decreased allowance below zero" before reaching _approve check
        vm.expectRevert("ERC20: decreased allowance below zero");
        token.decreaseAllowance(zeroAddress, 100 * 10**18);
    }
    
    /// @notice Test: Decrease allowance emits Approval event
    function testDecreaseAllowanceEmitsEvent() public {
        token.mint(owner, INITIAL_SUPPLY);
        token.approve(spender, 100 * 10**18);
        uint256 decrease = 50 * 10**18;
        
        vm.expectEmit(true, true, false, true);
        emit Approval(owner, spender, 50 * 10**18);
        
        token.decreaseAllowance(spender, decrease);
    }
    
    // ============ BalanceOf Tests ============
    
    /// @notice Test: BalanceOf returns correct balance
    function testBalanceOf() public {
        token.mint(user1, INITIAL_SUPPLY);
        
        assertEq(token.balanceOf(user1), INITIAL_SUPPLY, "Balance should match");
        assertEq(token.balanceOf(user2), 0, "Other user balance should be 0");
    }
    
    /// @notice Test: BalanceOf zero address
    function testBalanceOfZeroAddress() public view {
        assertEq(token.balanceOf(zeroAddress), 0, "Zero address balance should be 0");
    }
    
    // ============ TotalSupply Tests ============
    
    /// @notice Test: TotalSupply increases with mint
    function testTotalSupplyIncreases() public {
        assertEq(token.totalSupply(), 0, "Initial supply should be 0");
        
        token.mint(user1, 100 * 10**18);
        assertEq(token.totalSupply(), 100 * 10**18, "Supply should increase");
        
        token.mint(user2, 200 * 10**18);
        assertEq(token.totalSupply(), 300 * 10**18, "Supply should increase further");
    }
    
    /// @notice Test: TotalSupply decreases with burn
    function testTotalSupplyDecreases() public {
        token.mint(user1, INITIAL_SUPPLY);
        assertEq(token.totalSupply(), INITIAL_SUPPLY, "Supply after mint");
        
        vm.prank(user1);
        token.burn(user1, 100 * 10**18);
        assertEq(token.totalSupply(), INITIAL_SUPPLY - 100 * 10**18, "Supply should decrease");
    }
    
    // ============ Integration Tests ============
    
    /// @notice Test: Complete transfer flow
    function testCompleteTransferFlow() public {
        token.mint(owner, INITIAL_SUPPLY);
        
        // Transfer to user1
        token.transfer(user1, 100 * 10**18);
        assertEq(token.balanceOf(user1), 100 * 10**18, "User1 should receive tokens");
        
        // User1 transfers to user2
        vm.prank(user1);
        token.transfer(user2, 50 * 10**18);
        assertEq(token.balanceOf(user1), 50 * 10**18, "User1 balance should decrease");
        assertEq(token.balanceOf(user2), 50 * 10**18, "User2 should receive tokens");
    }
    
    /// @notice Test: Complete approval and transferFrom flow
    function testCompleteApprovalFlow() public {
        token.mint(owner, INITIAL_SUPPLY);
        
        // Approve spender
        token.approve(spender, 100 * 10**18);
        assertEq(token.allowance(owner, spender), 100 * 10**18, "Allowance set");
        
        // Spender transfers from owner
        vm.prank(spender);
        token.transferFrom(owner, user1, 50 * 10**18);
        assertEq(token.balanceOf(user1), 50 * 10**18, "User1 should receive tokens");
        assertEq(token.allowance(owner, spender), 50 * 10**18, "Allowance should decrease");
        
        // Spender transfers remaining
        vm.prank(spender);
        token.transferFrom(owner, user2, 50 * 10**18);
        assertEq(token.balanceOf(user2), 50 * 10**18, "User2 should receive tokens");
        assertEq(token.allowance(owner, spender), 0, "Allowance should be zero");
    }
}

