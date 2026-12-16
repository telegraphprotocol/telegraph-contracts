// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./AdvBase.sol";

/// Sets and clears fresh slots in one call: EIP-3529 gives the tx sender 19,900 gas back per slot.
contract ClearingCallback {
    uint256[64] internal s;
    uint256 internal immutable n;

    constructor(uint256 n_) {
        n = n_;
    }

    function subnetMessage(uint256, bool, OnChainData calldata, string calldata) external {
        for (uint256 i; i < n; i++) s[i] = 1;
        for (uint256 i; i < n; i++) s[i] = 0;
    }
}

/// Spends every unit of gas it is given.
contract BurningCallback {
    function subnetMessage(uint256, bool, OnChainData calldata, string calldata) external pure {
        while (true) {}
    }
}

/// N1: the agent's callback runs inside the gas the pool refunds. One that earns
/// EVM storage refunds made the pool pay the node key more than the tx cost it.
/// Now the callback's gas is left out of the refund (the node key pays it).
/// Jobs are made in setUp so each resolution is its own tx, as on chain.
contract GasRefundCallbackTest is AdvBase {
    string internal constant NAME = "FX_NOW_EUR";
    uint256 internal constant PRICE = 20 gwei;
    uint256 internal noneJob;
    uint256 internal clearingJob;
    uint256 internal burningJob;

    function setUp() public override {
        super.setUp();
        vm.startPrank(owner);
        IntentCatalogFacet(diamond).addIntent(NAME, "USD/EUR mid-market rate.", _fxEurSpec());
        WalletFacet(payable(diamond)).setGasRefundMaxPrice(50 gwei);
        vm.stopPrank();
        vm.deal(address(this), 10 ether);
        WalletFacet(payable(diamond)).fundGasSubsidyPool{value: 10 ether}();
        _fund(attacker, 100 * USDC);
        OnChainData memory none;
        bytes32 intent = keccak256(bytes(NAME));
        vm.startPrank(attacker);
        noneJob = JobFacet(diamond).createJob(intent, none, address(0));
        clearingJob = JobFacet(diamond).createJob(intent, none, address(new ClearingCallback(10)));
        burningJob = JobFacet(diamond).createJob(intent, none, address(new BurningCallback()));
        vm.stopPrank();
    }

    /// What the pool paid the node key vs what the tx cost it (an upper bound on the cost side).
    function _send(bytes memory data) internal returns (uint256 paid, uint256 cost) {
        vm.txGasPrice(PRICE);
        uint256 before = node.balance;
        vm.prank(node, node);
        (bool ok,) = diamond.call{gas: 1_500_000}(data);
        require(ok, "tx reverted");
        Vm.Gas memory g = vm.lastCallGas();
        paid = node.balance - before;
        uint256 gross = 21_000 + 16 * data.length + uint256(g.gasTotalUsed);
        uint256 back = uint256(int256(g.gasRefunded));
        if (back > gross / 5) back = gross / 5;
        cost = (gross - back) * PRICE;
    }

    function _fail(uint256 id) internal returns (uint256, uint256) {
        return _send(abi.encodeCall(JobFacet.failJob, (id, uint8(1), bytes(""), uint256(0))));
    }

    function _resolve(uint256 id) internal returns (uint256, uint256) {
        OnChainData memory none;
        return _send(abi.encodeCall(JobFacet.transitionToTerminal, (id, keccak256("out"), address(0xA11CE), bytes(""), 0, none)));
    }

    /// N1 itself (failed on 4cc29019): the callback clears 10 fresh slots.
    function test_failJobCallbackClearsNeverOverpay() public {
        (uint256 paid, uint256 cost) = _fail(clearingJob);
        assertGt(paid, 0, "refund paid");
        assertLe(paid, cost, "refund above the real cost");
    }

    function test_resolveJobCallbackClearsNeverOverpay() public {
        (uint256 paid, uint256 cost) = _resolve(clearingJob);
        assertGt(paid, 0, "refund paid");
        assertLe(paid, cost, "refund above the real cost");
    }

    /// A callback that burns its whole stipend (it reverts out of gas) is not refunded either.
    function test_burningCallbackNeverOverpays() public {
        (uint256 paid, uint256 cost) = _fail(burningJob);
        assertLe(paid, cost, "refund above the real cost");
    }

    /// Control: a job with no callback is refunded as before, at or under cost.
    function test_noCallbackRefundUnchanged() public {
        (uint256 paid, uint256 cost) = _fail(noneJob);
        assertGt(paid, 0, "refund paid");
        assertLe(paid, cost, "refund above the real cost");
        assertGt(paid, cost / 2, "refund fell short");
    }
}
