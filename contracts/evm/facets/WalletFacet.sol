// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/DiamondStorage.sol";
import "../libraries/LibGasRefund.sol";
import "../libraries/LibBounds.sol";
import "../libraries/LibDiamond.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/utils/Address.sol";

contract WalletFacet {
    using DiamondStorage for DiamondStorage.AppStorage;

    event GasSubsidyReimbursed(address indexed node, uint256 amount);
    event GasSubsidyPoolFunded(address indexed funder, uint256 amount);
    event GasReimbursedPathB(address indexed node, uint256 ethAmount, address indexed user);
    event GasReimbursementFailed(address indexed node, uint256 gasCost, address indexed user);
    event GasUsdcRateSet(uint256 oldRate, uint256 newRate);

    function gasReserveBalance(address user) external view returns (uint256) {
        return DiamondStorage.getStorage().gasReserve[user];
    }

    function fundGasSubsidyPool() external payable {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        ds.gasSubsidyPool += msg.value;
        emit GasSubsidyPoolFunded(msg.sender, msg.value);
    }

    function gasSubsidyPoolBalance() external view returns (uint256) {
        return DiamondStorage.getStorage().gasSubsidyPool;
    }

    event GasRefundMaxPriceSet(uint256 maxGasPrice);

    /// @notice The highest gas price (wei) at which the node key's protocol
    /// transactions are refunded from the Gas Subsidy Pool (LibGasRefund).
    /// 0 turns refunds off.
    function setGasRefundMaxPrice(uint256 maxGasPrice) external {
        LibDiamond.enforceIsContractOwner();
        (, uint256 bound,,) = LibBounds.get();
        require(maxGasPrice <= bound, "max gas price above the bound");
        LibGasRefund.layout().maxGasPrice = maxGasPrice;
        emit GasRefundMaxPriceSet(maxGasPrice);
    }

    function gasRefundMaxPrice() external view returns (uint256) {
        return LibGasRefund.layout().maxGasPrice;
    }

    /// @notice The gas a refund adds to the measured window for the
    /// transaction's base cost and dispatch. Re-tune when a fork changes the
    /// base cost; bounded (LibGasRefund).
    function setGasRefundOverhead(uint256 overhead) external {
        LibDiamond.enforceIsContractOwner();
        LibGasRefund.setOverhead(overhead);
    }

    function gasRefundOverhead() external view returns (uint256) {
        return LibGasRefund.overhead();
    }

    /// @notice Owner pays pool ETH to the node key (settlement oracle) only: the one account the pool refunds.
    function reimburseFromSubsidy(address payable node, uint256 amount) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();
        require(node == ds.settlementOracle && node != address(0), "not the node key");
        require(amount <= ds.gasSubsidyPool, "insufficient subsidy pool");

        ds.gasSubsidyPool -= amount;
        Address.sendValue(node, amount);
        emit GasSubsidyReimbursed(node, amount);
    }

    function setGasUsdcRate(uint256 rate) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();

        uint256 old = ds.gasUsdcRate;
        ds.gasUsdcRate = rate;
        emit GasUsdcRateSet(old, rate);
    }

    function reimburseGas(address user, address payable node, uint256 gasCost) external {
        require(msg.sender == address(this), "internal only");

        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();

        // Path B: ETH subsidy pool (direct, no conversion needed)
        if (gasCost > 0 && ds.gasSubsidyPool >= gasCost) {
            ds.gasSubsidyPool -= gasCost;
            (bool ok,) = node.call{value: gasCost}("");
            if (ok) {
                emit GasReimbursedPathB(node, gasCost, user);
                return;
            }
            ds.gasSubsidyPool += gasCost;
        }

        // Neither path covered — node absorbs cost (no revert per whitepaper)
        emit GasReimbursementFailed(node, gasCost, user);
    }

    receive() external payable {
        DiamondStorage.getStorage().gasSubsidyPool += msg.value;
        emit GasSubsidyPoolFunded(msg.sender, msg.value);
    }
}
