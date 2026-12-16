// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/utils/Address.sol";
import "../libraries/LibDiamond.sol";
import "../libraries/DiamondStorage.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/**
 * @title GasFacet
 * @notice Gas deposit/reimbursement functions for PortContract
 * @dev This facet is upgradeable via diamondCut
 */
contract GasFacet {
    using DiamondStorage for DiamondStorage.AppStorage;
    using Address for address payable;

    event GasDeposited(address indexed depositor, uint256 amount, uint256 newBalance);
    event GasReimbursed(address indexed node, uint256 amount, address indexed user, uint256 remainingBalance);
    event ERC20AllowanceSet(address indexed user, address indexed token, uint256 amount);
    event NativeWithdrawalRequested(address indexed user);
    event NativeWithdrawalExecuted(address indexed user, uint256 amount, address indexed manager);
    event WithdrawalManagerSet(address indexed oldManager, address indexed newManager);

    /**
     * @notice User deposits native tokens to their gas balance
     * @param amount The amount of native tokens to deposit
     */
    function depositGas(uint256 amount) external payable {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        
        require(msg.value == amount, "Amount mismatch: msg.value must equal amount parameter");
        require(amount > 0, "Amount must be greater than 0");
        ds.userGasBalances[msg.sender] = ds.userGasBalances[msg.sender] + amount;
        emit GasDeposited(msg.sender, amount, ds.userGasBalances[msg.sender]);
    }
    
    /**
     * @notice Get user's gas balance
     * @param user The user address
     * @return The user's gas balance
     */
    function getUserGasBalance(address user) external view returns (uint256) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        return ds.userGasBalances[user];
    }
    
    /**
     * @notice User sets ERC20 allowance
     * @param tokenAddress The ERC20 token address
     * @param amount The amount of ERC20 tokens to allow
     */
    function setERC20Allowance(address tokenAddress, uint256 amount, uint256) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        
        IERC20 token = IERC20(tokenAddress);
        uint256 currentAllowance = token.allowance(msg.sender, address(this));
        require(currentAllowance >= amount, "Insufficient ERC20 allowance. Please approve this contract first.");
        ds.erc20Allowances[msg.sender][tokenAddress] = amount;
        emit ERC20AllowanceSet(msg.sender, tokenAddress, amount);
    }
    
    /**
     * @notice User requests withdrawal of their native tokens
     */
    function requestNativeWithdraw() external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        
        uint256 balance = ds.userGasBalances[msg.sender];
        require(balance > 0, "No balance to withdraw");
        require(!ds.withdrawalRequested[msg.sender], "Withdrawal already requested");
        ds.withdrawalRequested[msg.sender] = true;
        emit NativeWithdrawalRequested(msg.sender);
    }
    
    /**
     * @notice Manager executes native withdrawal for a user
     * @param user The address of the user to withdraw for
     */
    function executeNativeWithdraw(address user) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        
        LibDiamond.enforceIsContractOwner();
        require(user != address(0), "Invalid user address");
        uint256 amount = ds.userGasBalances[user];
        require(amount > 0, "No balance to withdraw");
        require(ds.withdrawalRequested[user], "No withdrawal requested");
        
        ds.userGasBalances[user] = 0;
        ds.withdrawalRequested[user] = false;
        payable(user).sendValue(amount);
        emit NativeWithdrawalExecuted(user, amount, msg.sender);
    }

    /**
     * @notice Set withdrawal manager address
     * @param manager The address of the new withdrawal manager
     */
    function setWithdrawalManager(address manager) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        
        LibDiamond.enforceIsContractOwner();
        address oldManager = ds.withdrawalManager;
        ds.withdrawalManager = manager;
        
        emit WithdrawalManagerSet(oldManager, manager);
    }
    
    /**
     * @notice Set node manager for a signer
     * @param signer The signer address
     * @param manager The manager address (address(0) = no manager)
     */
    function setNodeManager(address signer, address manager) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        
        LibDiamond.enforceIsContractOwner();
        require(ds.isValidSigner[signer], "Signer must be valid");
        ds.nodeManagers[signer] = manager;
    }
}

