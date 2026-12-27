// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "./DiamondStorage.sol";
import "./LibLedger.sol";
import "./LibGasRefund.sol";

/// @notice Optional flat USDC fee escrowed for jobs with a callback contract.
/// Default 0 (off). Covers node ETH gas on L2 without an oracle or new
/// resolution selectors: paid to the resolving caller if the callback ran,
/// refunded to the agent's ledger otherwise. It is on top of maxBudget, which
/// caps only the miners' pay (accepted, Talha F13/F14).
library LibCallbackFee {
    using SafeERC20 for IERC20;

    bytes32 internal constant SLOT = keccak256("telegraph.jobs.callback.fee.v1");
    uint64 internal constant MAX_FEE = 1_000_000; // $1.00 USDC (6 decimals)

    event CallbackFeeSet(uint256 fee);
    event CallbackFeeSettled(uint256 indexed jobId, address indexed recipient, uint256 amount, bool ran);

    struct Layout {
        uint64 fee;
        mapping(uint256 => uint64) feeByJob;
    }

    function layout() internal pure returns (Layout storage l) {
        bytes32 s = SLOT;
        assembly { l.slot := s }
    }

    function setFee(uint256 amount) internal {
        require(amount <= MAX_FEE, "callback fee above max");
        layout().fee = uint64(amount);
        emit CallbackFeeSet(amount);
    }

    function fee() internal view returns (uint256) {
        return layout().fee;
    }

    function feeOf(uint256 jobId) internal view returns (uint256) {
        return layout().feeByJob[jobId];
    }

    /// @notice Escrows the configured flat fee from agent when creating a job with a callback.
    function take(uint256 jobId, address agent) internal {
        Layout storage l = layout();
        uint64 f = l.fee;
        if (f == 0) return;
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        IERC20(ds.usdcToken).safeTransferFrom(agent, address(this), f);
        ds.totalJobBudget += f;
        l.feeByJob[jobId] = f;
    }

    /// @notice Releases the job's escrowed callback fee: to recipient if the callback ran, else to agent.
    function settleOut(uint256 jobId, address agent, bool ran, address recipient) internal {
        Layout storage l = layout();
        uint64 f = l.feeByJob[jobId];
        if (f == 0) return;
        delete l.feeByJob[jobId];
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        ds.totalJobBudget -= f;
        if (ds.totalJobBudget == 0) LibGasRefund.noteCleared(1);
        address to = ran ? recipient : agent;
        LibLedger.deposit(to, f);
        emit CallbackFeeSettled(jobId, to, f, ran);
    }
}
