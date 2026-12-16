// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibLedger.sol";
import "./LibLedgerProof.sol";
import "./LibEscrow.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title LibLedgerUserOps
/// @notice LedgerFacet's withdraw and proof bodies; the facet's notes apply. A
/// linked library run through delegatecall on the diamond's storage with the
/// caller's msg.sender; separate only so the facet deploys in one transaction.
library LibLedgerUserOps {
    using SafeERC20 for IERC20;

    // Same signature as LedgerFacet's, so the logs are identical.
    event WithdrawExecuted(address indexed user, uint256 amount);
    event WithdrawShortPaid(address indexed user, uint256 owed, uint256 paid);

    /// @notice Pulls `amount` USDC from the caller into `beneficiary`'s deposits.
    function deposit(address beneficiary, uint256 amount) external {
        address usdc = DiamondStorage.getStorage().usdcToken;
        require(amount > 0, "Invalid amount");
        require(usdc != address(0), "USDC not set");
        LibLedger.deposit(beneficiary, amount);
        IERC20(usdc).safeTransferFrom(msg.sender, address(this), amount);
    }

    function setLimit(address key, uint256 v) external {
        LibLedger.setLimit(key, v);
    }

    function lenientLimit(address a) external view returns (uint256) {
        return LibLedger.lenientLimit(a);
    }

    /// @notice Sets the USDC token (the caller checked the owner); returns the old one.
    function setUSDCToken(address token) external returns (address old) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        require(token != address(0), "zero address");
        old = ds.usdcToken;
        require(old == address(0) || LibEscrow.usdcObligations(ds) == 0, "USDC owed: the token cannot change");
        ds.usdcToken = token;
    }

    /// @notice The cutoff path: the active root covers the request.
    function executeWithdraw(uint64 seq, LibLedger.LeafProof[] calldata proofs) external returns (uint256 paid) {
        LibLedger.Layout storage l = LibLedger.layout();
        LibLedger.Account storage a = l.accounts[msg.sender];
        require(a.requested > 0, "No pending withdrawal");
        require(seq == l.activeSeq, "ledger: stale proof, fetch a new one");
        (LibLedger.Root storage r,) = LibLedger.activeRoot();
        require(r.cutoff >= uint256(a.requestedAt) + LibLedger.REQUEST_LAG, "Withdrawal locked: wait for the next root");
        (uint64 chg, uint64 cred) = LibLedgerProof.resolve(r, msg.sender, proofs);
        return _pay(l, a, chg, cred);
    }

    /// @notice The fallback path: the active root, less every pending root's charge.
    function executeWithdrawFallback(uint64 activeSeq, LibLedger.LeafProof[][] calldata proofs)
        external
        returns (uint256 paid)
    {
        LibLedger.Layout storage l = LibLedger.layout();
        LibLedger.Account storage a = l.accounts[msg.sender];
        require(a.requested > 0, "No pending withdrawal");
        require(activeSeq == l.activeSeq, "ledger: stale proof, fetch a new one");
        require(
            block.timestamp >= uint256(a.requestedAt) + LibLedger.fallbackDelay(), "Withdrawal locked: fallback not open yet"
        );
        require(proofs.length != 0, "ledger: proofs do not match the pending roots");
        (LibLedger.Root storage r,) = LibLedger.activeRoot();
        (uint64 chg, uint64 cred) = LibLedgerProof.resolve(r, msg.sender, proofs[0]);
        // Every non-vetoed pending root is in the ring, so it is one of the last RING.
        uint256 latest = DiamondStorage.getStorage().stateSequence;
        uint256 s = latest >= activeSeq + LibLedger.RING ? latest - LibLedger.RING + 1 : activeSeq + 1;
        uint256 k = 1;
        for (; s <= latest; s++) {
            LibLedger.Root storage p = LibLedger.root(s);
            if (p.seq != s || LibLedger.isVetoed(p)) continue;
            require(k < proofs.length, "ledger: proofs do not match the pending roots");
            (uint64 c,) = LibLedgerProof.resolve(p, msg.sender, proofs[k++]);
            if (c > chg) chg = c;
        }
        require(k == proofs.length, "ledger: proofs do not match the pending roots");
        return _pay(l, a, chg, cred);
    }

    /// @notice `account`'s balance under root `seq` (0: no root), checked against its proof.
    function balanceOf(address account, uint64 seq, LibLedger.LeafProof[] calldata proofs)
        external
        view
        returns (uint256)
    {
        uint64 chg;
        uint64 cred;
        if (seq != 0) {
            LibLedger.Root storage r = LibLedger.root(seq);
            require(r.seq == seq, "ledger: no such root");
            (chg, cred) = LibLedgerProof.resolve(r, account, proofs);
        }
        return _balance(LibLedger.layout().accounts[account], chg, cred);
    }

    /// min(request, balance, escrow liability); clears the request; USDC last.
    function _pay(LibLedger.Layout storage l, LibLedger.Account storage a, uint256 chg, uint256 cred)
        private
        returns (uint256 paid)
    {
        paid = _balance(a, chg, cred);
        if (paid > a.requested) paid = a.requested;
        // Never past what all depositors are owed: an overdrawn account (a bad
        // root that activated) must not be paid from miners' unclaimed USDC.
        uint256 e = LibLedger.escrowLiability();
        if (paid > e) {
            emit WithdrawShortPaid(msg.sender, paid, e); // audit M1: escrow ran short
            paid = e;
        }
        require(paid > 0, "Nothing to withdraw");
        a.withdrawn += uint64(paid);
        l.totalWithdrawn += uint64(paid);
        a.requested = 0;
        a.requestedAt = 0;
        IERC20(DiamondStorage.getStorage().usdcToken).safeTransfer(msg.sender, paid);
        emit WithdrawExecuted(msg.sender, paid);
    }

    function _balance(LibLedger.Account storage a, uint256 chg, uint256 cred) private view returns (uint256) {
        uint256 plus = uint256(a.deposited) + cred;
        uint256 minus = chg + a.withdrawn;
        return plus > minus ? plus - minus : 0;
    }
}
