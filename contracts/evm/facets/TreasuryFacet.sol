// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/DiamondStorage.sol";
import "../libraries/LibEscrow.sol";
import "../libraries/LibMinerBond.sol";
import "../libraries/LibObligations.sol";
import "../libraries/LibDiamond.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/Address.sol";
import "../libraries/LibProtocolFees.sol";

contract TreasuryFacet {
    using DiamondStorage for DiamondStorage.AppStorage;
    using LibEscrow for DiamondStorage.AppStorage;
    using SafeERC20 for IERC20;

    event ProtocolFeeReceived(uint256 indexed epochId, uint256 amount);
    event TreasurySet(address indexed oldTreasury, address indexed newTreasury);
    event Rescued(address indexed token, address indexed to, uint256 amount);

    function receiveProtocolFee(uint256 epochId, uint256 amount) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        require(amount > 0, "zero fee");
        require(ds.usdcToken != address(0), "USDC not set");
        // Without a treasury the USDC would land here with no accounting at all —
        // neither owed nor reserved (report 2026-12-23, Juhan F-03).
        require(ds.treasury != address(0), "treasury not set");

        IERC20 usdc = IERC20(ds.usdcToken);
        usdc.safeTransferFrom(msg.sender, address(this), amount);

        if (ds.treasury != address(0)) LibProtocolFees.accrue(amount);

        emit ProtocolFeeReceived(epochId, amount);
    }

    function setTreasury(address payable _treasury) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();
        // AUD-14: with no treasury, job fees stranded, settlement stopped
        // charging its fee and emission stopped: each a different failure.
        require(_treasury != address(0), "zero treasury");

        address old = ds.treasury;
        ds.treasury = _treasury;
        emit TreasurySet(old, _treasury);
    }

    function getTreasury() external view returns (address) {
        return DiamondStorage.getStorage().treasury;
    }

    event ProtocolFeesClaimed(address indexed treasury, uint256 amount);

    /// @notice Pays the USDC protocol fees owed to the Treasury (audit #6).
    /// Anyone may call it: the USDC can only go to the Treasury address.
    function claimProtocolFees() external returns (uint256 amount) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        require(ds.treasury != address(0), "no treasury");
        LibProtocolFees.Layout storage f = LibProtocolFees.layout();
        amount = f.owed;
        require(amount > 0, "no fees owed");
        f.owed = 0;
        IERC20(ds.usdcToken).safeTransfer(ds.treasury, amount);
        emit ProtocolFeesClaimed(ds.treasury, amount);
    }

    function protocolFeesOwed() external view returns (uint256) {
        return LibProtocolFees.layout().owed;
    }

    // ── Bounded rescue (audit 2026-08-03, MF-09) ──────────────────────────────

    /// @notice Recover tokens the diamond holds that are not owed to anybody.
    ///
    /// Several failure modes leave value stranded with no exit: an epoch that settles
    /// while no swap route is configured (MF-04), MACHINA bought for an epoch whose
    /// merkle leaves regressed after a node restart (MF-03), and any token sent to the
    /// diamond by mistake. Before this function there was no path for any of it — the
    /// complete list of value movements in the diamond had no owner-directed exit.
    ///
    /// The important property is that this is NOT a drain. It is owner-gated *and*
    /// bounded by what the protocol owes:
    ///
    ///   USDC     may not touch agent escrow or budgets locked in Funded jobs
    ///   MACHINA  may not touch rewards that settled epochs have not paid out yet,
    ///            nor validator stake
    ///   other    unbounded — the diamond has no accounting obligations in them
    ///
    /// The bound is bookkeeping, not a security boundary (audit 2026-10-31 #3): x402
    /// payments that arrived but are not credited yet are in no obligation, so they
    /// would read as surplus here, so the settlement token is refused outright,
    /// and an owner can move anything with emergencyWithdraw anyway.
    function rescueERC20(address token, address to, uint256 amount) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();
        require(to != address(0), "zero recipient");
        require(amount > 0, "zero amount");
        // Unbooked x402 USDC is in no obligation, so it reads as surplus here
        // (security scan 2026-11-23 #47). A token switched away from stays rescuable.
        require(token != ds.usdcToken, "rescue: not the settlement token");

        uint256 held = IERC20(token).balanceOf(address(this));
        uint256 obligations = _obligations(ds, token);

        uint256 surplus = held > obligations ? held - obligations : 0;
        require(amount <= surplus, "exceeds unobligated balance");

        // safeTransfer (audit D-C08): a token whose transfer returns no bool,
        // such as mainnet USDT, would otherwise be stuck for good.
        IERC20(token).safeTransfer(to, amount);
        emit Rescued(token, to, amount);
    }

    // ── Break-glass recovery ──────────────────────────────────────────────────

    event EmergencyWithdrawal(address indexed token, address indexed to, uint256 amount, address indexed by);
    event EmergencyNativeWithdrawal(address indexed to, uint256 amount, address indexed by);

    /// @notice UNBOUNDED owner withdrawal of any ERC-20 the diamond holds.
    ///
    /// This is deliberately not `rescueERC20`. That function is bounded by
    /// `usdcObligations()` and `totalMachinaOwed` and therefore cannot touch agent
    /// escrow, funded job budgets, or unclaimed miner rewards — which is what
    /// makes it safe to use routinely. This one has no such bound and **can take
    /// user funds**.
    ///
    /// It exists because the audit found several ways for value to end up
    /// unreachable by any other path — an epoch whose MACHINA nobody ever claims
    /// keeps `totalMachinaOwed` inflated forever, WASM bonds posted before the
    /// bond was disabled are locked, and a mis-accounted obligation would
    /// permanently over-reserve. Without a break-glass those are dead losses.
    ///
    /// TRUST IMPLICATION, stated plainly: with this function routed, the owner
    /// key can drain the diamond. Every other admin power in this contract is
    /// scoped so that it cannot. Before mainnet this should be behind a timelock
    /// or a multi-sig: the owner should be a Safe.
    ///
    /// Prefer `rescueERC20` whenever the amount is within `rescuableBalance`;
    /// reach for this only when it is not, and expect to explain why. The
    /// settlement token (USDC) has only this path: `rescueERC20` refuses it.
    function emergencyWithdraw(address token, address to, uint256 amount) external {
        LibDiamond.enforceIsContractOwner();
        require(to != address(0), "zero recipient");
        require(amount > 0, "zero amount");

        IERC20(token).safeTransfer(to, amount);
        emit EmergencyWithdrawal(token, to, amount, msg.sender);
    }

    /// @notice UNBOUNDED owner withdrawal of native ETH.
    ///
    /// The diamond accumulates ETH in `gasSubsidyPool` (via `fundGasSubsidyPool`;
    /// plain ETH sent to the diamond lands in the Diamond's own empty `receive`
    /// and is NOT added to the pool, audit D-C09) and in `userGasBalances`. `reimburseFromSubsidy` can only pay out the subsidy
    /// pool's own accounting, and `executeNativeWithdraw` needs the user to have
    /// requested it — so ETH sent directly to the diamond, or stranded by a
    /// desynced counter, has no other exit. Same trust implication as above.
    function emergencyWithdrawNative(address payable to, uint256 amount) external {
        LibDiamond.enforceIsContractOwner();
        require(to != address(0), "zero recipient");
        require(amount > 0 && amount <= address(this).balance, "bad amount");

        // Deliberately does NOT decrement gasSubsidyPool: this is a recovery
        // path, and silently rewriting the pool's accounting to match a manual
        // withdrawal would hide the discrepancy that prompted it. Reconcile
        // explicitly afterwards.
        Address.sendValue(to, amount);
        emit EmergencyNativeWithdrawal(to, amount, msg.sender);
    }

    /// @notice How much of `token` could be rescued right now — i.e. the balance the
    /// diamond holds that is not owed to an agent or a miner. For USDC this also
    /// counts x402 USDC no root has booked or credited yet and what pending
    /// ledger roots will credit: rescuing it can make a later activation revert
    /// ("ledger: credits exceed USDC nobody is owed") until it is returned.
    function rescuableBalance(address token) external view returns (uint256) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        uint256 held = IERC20(token).balanceOf(address(this));
        uint256 obligations = _obligations(ds, token);
        return held > obligations ? held - obligations : 0;
    }

    /// @notice What the diamond holds in `token` for others: the bound
    /// rescueERC20 keeps. Unlike rescuableBalance it shows a shortfall
    /// (scripts/mainnet/audit.sh compares it with the balance; Talha 11-04 #11).
    function obligations(address token) external view returns (uint256) {
        return _obligations(DiamondStorage.getStorage(), token);
    }

    /// USDC: escrow under the active ledger root, job budgets and queued
    /// settlement USDC. MACHINA: unpaid
    /// rewards, validator stake (staked or unbonding) and bonds (LibObligations).
    /// Both when the stake token is USDC.
    function _obligations(DiamondStorage.AppStorage storage ds, address token) private view returns (uint256 o) {
        if (token == ds.usdcToken) o = ds.usdcObligations();
        if (token == ds.machinaToken) o += LibObligations.machina(ds);
    }
}
