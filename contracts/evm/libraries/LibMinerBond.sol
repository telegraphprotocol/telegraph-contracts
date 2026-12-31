// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title LibMinerBond
/// @notice The miner registration bond: fixed in USD, paid in USDC when the
/// registration is made or grows (Ahmed, 2026-11-05).
///
///     n         = unique intents in the registration
///     Bond_USD  = base + additional × min(n − 1, fullPriceIntents − 1)
///                      + bulk × max(n − fullPriceIntents, 0)
///
/// Genesis: base $1.00, additional $0.10, bulk $0.07 (30% off) from the tenth
/// intent — $1 for 1 intent, $1.87 for 10, $8.17 for 100. A registration that
/// grows pays only the difference; one that shrinks, or ends, gets back its
/// USDC pro rata (never slashed).
///
/// Own diamond storage slot. Append-only once deployed.
library LibMinerBond {
    using SafeERC20 for IERC20;

    bytes32 internal constant POSITION = keccak256("telegraph.minerbond.storage.v1");

    /// USD amounts in USDC base units (6 decimals). All zero: no bond.
    struct Params {
        uint64 baseUsd; // the first intent
        uint64 additionalUsd; // each further intent through fullPriceIntents
        uint64 bulkUsd; // each intent after that
        uint32 fullPriceIntents; // intents before the bulk price (9)
        uint32 releaseDelay; // seconds a released bond waits before withdrawal
    }

    struct Layout {
        Params params;
        /// Per registration: the USD its bond covers, and the USDC held for
        /// it. Only bonds posted before the per-miner bond below; folded into
        /// it on the registration's next change.
        mapping(uint256 => uint256) usd;
        mapping(uint256 => uint256) usdc;
        /// Per registrant: USDC released and not yet withdrawn, and when.
        mapping(address => uint256) released;
        mapping(address => uint64) unlockAt;
        /// Σ held + Σ released: USDC the diamond owes back. rescueERC20 may
        /// not touch it (TreasuryFacet).
        uint256 total;
        // ── Other fixed-value bonds (appended). Paid in USDC, released and
        //    withdrawn the same way. Provisional
        //    amounts (Ahmed, 2026-10-14). 0: none.
        uint64 adapterUsd; // a WASM adapter registration (held on WasmRecord.bondAmount)
        uint64 contributorUsd; // a material contributor wallet
        mapping(address => uint256) contributorUsdc;
        // ── Per-miner bond (appended). One bond per miner across all its
        //    bonded registrations, priced on the intents they declare in total
        //    (Ahmed, 2026-10-14: an additional registration pays only the
        //    increase, never another base; splitting one in two changes
        //    nothing). An intent declared by two registrations counts twice.
        mapping(address => uint256) minerIntents; // Σ intents of the miner's bonded registrations
        mapping(address => uint256) minerUsd; // USD the miner's bond covers
        mapping(address => uint256) minerUsdc; // USDC held for it
        mapping(uint256 => uint256) countedIntents; // per registration: its intents in minerIntents (0: none)
        // ── Adapter bonds counted in total (appended). Per WASM registration:
        //    the USDC posted for it here. A WASM registered under the old
        //    10,000 USDC WASM_BOND (before 2026-08-05) carries bondAmount
        //    too, but that USDC was never in total and is not released
        //    (audit D-R02).
        mapping(uint256 => uint256) adapterUsdc;
        // Released USDC whose wait was over when a later release came
        // (appended; audit L1). Withdrawable at once.
        mapping(address => uint256) unlocked;
        // Appended. Registrations imported while the migration was open: they
        // owe no bond until deregistered and registered again.
        mapping(uint256 => bool) bondFree;
    }

    function layout() internal pure returns (Layout storage l) {
        bytes32 position = POSITION;
        assembly {
            l.slot := position
        }
    }

    /// Bond_USD for `n` unique intents. Never set (fullPriceIntents 0): none.
    function usdFor(Params memory p, uint256 n) internal pure returns (uint256) {
        if (n == 0 || p.fullPriceIntents == 0) return 0;
        uint256 full = n < p.fullPriceIntents ? n : p.fullPriceIntents;
        return uint256(p.baseUsd) + uint256(p.additionalUsd) * (full - 1) + uint256(p.bulkUsd) * (n - full);
    }

    /// Takes `usd` of USDC from `from` into the diamond and returns it (0 for no
    /// bond).
    function post(Layout storage b, address from, uint256 usd) internal returns (uint256 usdc) {
        usdc = usd;
        if (usdc == 0) return 0;
        b.total += usdc;
        IERC20(DiamondStorage.getStorage().usdcToken).safeTransferFrom(from, address(this), usdc);
    }

    /// Releases `usdc` to `to`, withdrawable (withdrawMinerBond) after the
    /// release delay. USDC released earlier whose wait is over stays
    /// withdrawable (`unlocked`), not re-locked by this one.
    /// shortcut: one unlock time per address, so USDC released earlier and still
    /// waiting waits for this release's time too; a per-release queue if that matters.
    function release(Layout storage b, address to, uint256 usdc) internal returns (uint64 at) {
        at = uint64(block.timestamp) + b.params.releaseDelay;
        uint256 held = b.released[to];
        if (block.timestamp >= b.unlockAt[to]) {
            b.unlocked[to] += held;
            held = 0;
        }
        b.released[to] = held + usdc;
        b.unlockAt[to] = at;
    }
}
