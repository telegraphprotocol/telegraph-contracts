// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";

/// @title LibGasRefund
/// @notice Pays the node key back from the Gas Subsidy Pool for the protocol
/// transactions only it is obliged to send: settling an epoch, swap tranches,
/// proposing and activating entitlement roots, minting the day's emission,
/// resolving a job. The protocol funds its own operation (whitepaper v1 §7.1;
/// Ahmed 2026-10-03: "we fund the submissions").
///
/// Bounded so a stolen node key cannot profit from it:
///   - only `settlementOracle` is refunded; anyone else calling a
///     permissionless duty pays their own gas;
///   - the price is min(tx.gasprice, the owner's cap), and the cap is 0 (off)
///     until the owner sets it;
///   - calldata is refunded at 4 gas a byte, the cheapest rate, so padding a
///     transaction never earns more than it costs;
///   - it pays at most what the pool holds, and a failed or empty refund never
///     reverts the duty it follows;
///   - a storage slot the duty empties already hands the sender gas back
///     (EIP-3529), so each one the duty reports (noteCleared) is taken off,
///     up to the fifth of the gas the EVM gives back at most.
///   - an agent's callback runs on a fixed stipend inside the duty; its gas is
///     left out (exclude), because the code the agent chose could earn
///     refunds nobody can report. The node key pays it for now.
/// So the most a stolen key can take is the pool, which the Treasury tops up
/// in small amounts.
library LibGasRefund {
    bytes32 internal constant POSITION = keccak256("telegraph.gasrefund.v1");

    /// What the measured window misses: the transaction's 21,000 base cost, and
    /// the diamond's dispatch plus the refund transfer and bookkeeping after
    /// the measurement. Those measure 16,800 gas on a swap tranche and 19,600
    /// on submitEpoch; 15,000 keeps every refund at or under what the duty
    /// cost (GasRefund.t.sol). Calldata beyond 4 gas a byte is deliberately not
    /// covered: a refund a little short is safe, one a little generous is
    /// something a stolen key could farm.
    uint256 internal constant OVERHEAD = 21_000 + 15_000;

    /// EIP-3529's refund for setting a slot from non-zero to zero.
    uint256 internal constant CLEAR_REFUND = 4_800;

    /// Transient: slots this transaction emptied so far (noteCleared).
    bytes32 internal constant CLEARED = keccak256("telegraph.gasrefund.cleared");

    struct Layout {
        uint256 maxGasPrice;
        // setOverhead; 0 = OVERHEAD. Re-tuned when a fork changes the base
        // cost, keeping each refund at or under the real cost. Calldata stays
        // at 4 a byte: any higher rate pays a padded duty more than it costs.
        uint32 overhead;
    }

    uint256 internal constant MIN_OVERHEAD = 10_000;
    /// Under the smallest measured real overhead (21,000 + 16,800 on a swap
    /// tranche): above it a stolen node key would profit on refunded calls.
    uint256 internal constant MAX_OVERHEAD = 37_000;

    event GasRefundOverheadSet(uint256 overhead);

    event GasRefunded(address indexed node, uint256 gasUsed, uint256 price, uint256 amount);
    /// The node key was owed a refund and got none: amount 0 = the pool is empty, else the transfer failed.
    event GasRefundFailed(address indexed node, uint256 gasUsed, uint256 price, uint256 amount);

    function layout() internal pure returns (Layout storage l) {
        bytes32 position = POSITION;
        assembly {
            l.slot := position
        }
    }

    /// @notice The gas added to the measured window: the owner's value, or OVERHEAD until set.
    function overhead() internal view returns (uint256) {
        uint256 o = layout().overhead;
        return o == 0 ? OVERHEAD : o;
    }

    /// @notice Bounded so a mistake cannot pay the node key more than it spent.
    function setOverhead(uint256 o) internal {
        require(o >= MIN_OVERHEAD && o <= MAX_OVERHEAD, "overhead out of bounds");
        layout().overhead = uint32(o);
        emit GasRefundOverheadSet(o);
    }

    /// @notice Records `n` storage slots set from non-zero to zero. Code that
    /// empties a slot a refunded duty can reach calls it, so the refund leaves
    /// out the gas the EVM already gives back. A no-op outside such duties.
    function noteCleared(uint256 n) internal {
        bytes32 slot = CLEARED;
        assembly ("memory-safe") {
            tstore(slot, add(tload(slot), n))
        }
    }

    /// Transient: gas the agent's callbacks used this transaction (exclude).
    bytes32 internal constant EXCLUDED = keccak256("telegraph.gasrefund.excluded");

    /// @notice Leaves `used` gas out of this transaction's refund: the gas an agent's callback used.
    function exclude(uint256 used) internal {
        bytes32 slot = EXCLUDED;
        assembly ("memory-safe") {
            tstore(slot, add(tload(slot), used))
        }
    }

    /// @param startGas gasleft() at the top of the refunded function.
    function refund(uint256 startGas) internal {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        if (msg.sender != ds.settlementOracle || msg.sender == address(0)) return;
        if (msg.sender.code.length != 0) return; // a batching contract would be paid the base tx cost per call
        uint256 price = tx.gasprice;
        uint256 cap = layout().maxGasPrice;
        if (price > cap) price = cap;
        if (price == 0) return;

        uint256 o = overhead(); // read first, so its storage read is inside the measured window
        uint256 gasUsed = startGas - gasleft() + o + msg.data.length * 4;
        uint256 cleared;
        bytes32 slot = CLEARED;
        bytes32 xslot = EXCLUDED;
        uint256 excluded;
        assembly ("memory-safe") {
            cleared := tload(slot)
            tstore(slot, 0)
            excluded := tload(xslot)
            tstore(xslot, 0)
        }
        gasUsed -= excluded; // inside the window, so never above it
        // The EVM gives back at most a fifth of a transaction's gas, and
        // gasUsed is at most the real gas, so this never takes off too little.
        uint256 back = cleared * CLEAR_REFUND;
        if (back > gasUsed / 5) back = gasUsed / 5;
        gasUsed -= back;
        uint256 amount = gasUsed * price;
        if (amount > ds.gasSubsidyPool) amount = ds.gasSubsidyPool;
        if (amount == 0) {
            emit GasRefundFailed(msg.sender, gasUsed, price, 0);
            return;
        }

        ds.gasSubsidyPool -= amount;
        (bool ok,) = msg.sender.call{value: amount, gas: 10_000}("");
        if (!ok) {
            ds.gasSubsidyPool += amount;
            emit GasRefundFailed(msg.sender, gasUsed, price, amount);
            return;
        }
        emit GasRefunded(msg.sender, gasUsed, price, amount);
    }
}
