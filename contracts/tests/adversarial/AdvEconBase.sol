// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./AdvBase.sol";
import "../LedgerTree.sol";

/// AdvBase plus the node's settlement steps: honest or hostile ledger roots,
/// entitlement roots with one leaf per class, activation after the 6 h delay.
abstract contract AdvEconBase is AdvBase {
    string internal constant FX = "FX_NOW_EUR";
    bytes32 internal fxId;
    uint256 internal epochN;

    function setUp() public virtual override {
        super.setUp();
        fxId = keccak256(bytes(FX));
        vm.prank(owner);
        IntentCatalogFacet(diamond).addIntent(FX, "EUR rate", _fxEurSpec());
    }

    function _now() internal view returns (uint256) {
        return vm.getBlockTimestamp();
    }

    function _l(address a, uint256 c, uint256 r) internal pure returns (LedgerTree.Leaf memory) {
        return LedgerTree.Leaf(a, uint64(c), uint64(r));
    }

    function _ls(LedgerTree.Leaf memory x) internal pure returns (LedgerTree.Leaf[] memory ls) {
        ls = new LedgerTree.Leaf[](1);
        ls[0] = x;
    }

    /// Sorted by address, as the node builds it.
    function _ls(LedgerTree.Leaf memory x, LedgerTree.Leaf memory y) internal pure returns (LedgerTree.Leaf[] memory ls) {
        ls = new LedgerTree.Leaf[](2);
        (ls[0], ls[1]) = x.a < y.a ? (x, y) : (y, x);
    }

    /// Waits out the 4 h spacing, then the node settles the next epoch with a
    /// root over `ls` (cutoff now) and entitlement roots `er`.
    function _submit(LedgerTree.Leaf[] memory ls, uint256 booked, LibEntitlement.Roots memory er)
        internal
        returns (uint64 seq, LedgerTree.Node[][] memory T)
    {
        vm.warp(_now() + 4 hours);
        T = LedgerTree.build(ls);
        LibLedger.Header memory h = LedgerTree.header(T, ls.length, booked, _now());
        vm.prank(node);
        SettlementFacet(diamond).submitEpoch(++epochN, LibEntitlement.protocolStateRoot(er), "", 0, 0, h);
        seq = uint64(SettlementFacet(diamond).stateSequence());
    }

    function _submit(LedgerTree.Leaf[] memory ls) internal returns (uint64 seq, LedgerTree.Node[][] memory T) {
        LibEntitlement.Roots memory none;
        return _submit(ls, 0, none);
    }

    function _activateAt(uint64 seq) internal {
        LibLedger.Root memory r = LedgerFacet(diamond).ledgerRoot(seq);
        if (_now() < uint256(r.acceptedAt) + 6 hours) vm.warp(uint256(r.acceptedAt) + 6 hours);
        LedgerFacet(diamond).activateLedger(seq);
    }

    /// Entitlement roots paying `ev` (evaluator leaf) and miner registration
    /// `mid` (miner leaf); one leaf per tree, so each proof is empty.
    function _roots(address ev, uint256 evLife, uint256 mid, uint256 mLife, uint256 mToTreasury, uint256 evToTreasury)
        internal
        pure
        returns (LibEntitlement.Roots memory r)
    {
        if (ev != address(0)) r.evaluatorRoot = LibEntitlement.accountLeaf(ev, evLife);
        r.evaluatorTotal = evLife;
        if (mid != 0) r.minerRoot = LibEntitlement.minerLeaf(mid, mLife);
        r.minerTotal = mLife;
        r.minerToTreasury = mToTreasury;
        r.evaluatorToTreasury = evToTreasury;
    }

    function _deposit(address who, uint256 amount) internal {
        usdc.mint(who, amount);
        vm.startPrank(who);
        usdc.approve(diamond, type(uint256).max);
        LedgerFacet(diamond).depositUSDC(amount);
        vm.stopPrank();
    }

    function _pools() internal view returns (uint256 minerIn, uint256 evaluatorIn, uint256 unclaimed) {
        return RevenueFacet(diamond).revenuePools();
    }

    function _liability() internal view returns (uint256 e) {
        (,,, e,) = LedgerFacet(diamond).ledgerTotals();
    }

    /// USDC held minus every USDC obligation; never negative on a solvent diamond.
    function _slack() internal view returns (int256) {
        return int256(usdc.balanceOf(diamond)) - int256(TreasuryFacet(diamond).obligations(address(usdc)));
    }
}
