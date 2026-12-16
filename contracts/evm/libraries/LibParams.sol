// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

/// @title LibParams
/// @notice Economic and timing values that used to be constants, now set by
/// the admin (AdminFacet.setProtocolParams) within bounds, so they can change
/// without a contract upgrade. Until the admin sets them, every value is its
/// genesis default, exactly the old constant: deploying this changes nothing.
///
/// The bounds keep each value where the protocol stays safe: a withdrawal
/// still waits for at least one settled block, an unbonding validator still
/// waits a week, a job callback still fits in a transaction, the revenue
/// split still sums to at most 100%.
///
/// Own diamond storage slot. Append-only once deployed.
///
/// A field added in a later upgrade (AUDIT #4): append it to Params (Params
/// stays Layout's last member), bump VERSION, and read it as its default while
/// `version` is below the VERSION that added it (in get() and its getter). A
/// diamond whose params were set before stores 0 in the new field until the
/// owner sets params again. Never read 0 as "unset": 0 is a real value for
/// some settings. docs/dev-docs/contract-storage.md.
library LibParams {
    bytes32 internal constant POSITION = keccak256("telegraph.params.v1");
    /// The Params generation setProtocolParams writes.
    uint8 internal constant VERSION = 1;

    struct Params {
        uint32 withdrawBlocks; // settled blocks a withdrawal waits (genesis 2)
        uint32 withdrawFallback; // ...or this many seconds, whichever first (7 days)
        uint32 jobCancelDelay; // seconds before a job's creator may cancel it (1 hour)
        uint32 jobCallbackGas; // gas a job's callback gets (300,000)
        uint32 unbondPeriod; // seconds an unbonding validator waits (21 days)
        uint64 minerMinPriceUsdc; // floor for a miner's minPriceUsdc, USDC 6 decimals (10,000 = $0.01)
        uint64 validatorMinStakeUsd; // unused until validator stake is decided; 0 = none
        uint16 validatorBps; // revenue share for our validator (2,000)
        uint16 evaluatorBps; // revenue share for evaluators (4,000); miners get the rest (4,000)
        uint16 adapterBps; // of each intent's evaluator share, to the adapter (3,750 = 15% of revenue); material gets the rest
    }

    struct Layout {
        bool set;
        uint8 version; // VERSION when params were last set; shares set's slot
        Params params;
    }

    function layout() internal pure returns (Layout storage l) {
        bytes32 position = POSITION;
        assembly {
            l.slot := position
        }
    }

    /// The genesis values: the constants these parameters replace.
    function defaults() internal pure returns (Params memory) {
        return Params({
            withdrawBlocks: 2,
            withdrawFallback: 7 days,
            jobCancelDelay: 1 hours,
            jobCallbackGas: 300_000,
            unbondPeriod: 21 days,
            minerMinPriceUsdc: 10_000,
            validatorMinStakeUsd: 0,
            validatorBps: 2000,
            evaluatorBps: 4000,
            adapterBps: 3750
        });
    }

    /// The values in force.
    function get() internal view returns (Params memory) {
        Layout storage l = layout();
        return l.set ? l.params : defaults();
    }

    // Single values in force, for the facets that need one (a struct copy
    // costs code and gas). Each default is the one in defaults().

    function jobCancelDelay() internal view returns (uint256) {
        Layout storage l = layout();
        return l.set ? l.params.jobCancelDelay : 1 hours;
    }

    function jobCallbackGas() internal view returns (uint256) {
        Layout storage l = layout();
        return l.set ? l.params.jobCallbackGas : 300_000;
    }

    /// @notice The callback's stipend, reverting unless the call can get all
    /// of it (EIP-150 forwards at most 63/64 of the gas left) with room to
    /// finish after. Otherwise a tight gas limit starves the callback while
    /// the job still resolves, and a gas estimate does exactly that.
    function callbackGas() internal view returns (uint256 g) {
        g = jobCallbackGas();
        require(gasleft() >= g + g / 63 + 20_000, "not enough gas for the callback");
    }

    function unbondPeriod() internal view returns (uint256) {
        Layout storage l = layout();
        return l.set ? l.params.unbondPeriod : 21 days;
    }

    function minerMinPriceUsdc() internal view returns (uint256) {
        Layout storage l = layout();
        return l.set ? l.params.minerMinPriceUsdc : 10_000;
    }

    function validatorMinStakeUsd() internal view returns (uint256) {
        Layout storage l = layout();
        return l.set ? l.params.validatorMinStakeUsd : 0;
    }

    /// @dev Reverts unless every value is within its bounds.
    function check(Params memory p) internal pure {
        // At least 2: what an agent used before asking sits in the open block
        // and possibly a closed one still being submitted (EscrowFacet).
        require(p.withdrawBlocks >= 2 && p.withdrawBlocks <= 10, "withdrawBlocks out of bounds");
        // The fallback must not open before withdrawBlocks blocks can settle,
        // or an agent takes back what it used: the node refuses blocks longer
        // than 72h (/internal/epoch-duration), so allow 3 days per block.
        require(
            p.withdrawFallback >= uint256(p.withdrawBlocks) * 3 days && p.withdrawFallback <= 30 days,
            "withdrawFallback out of bounds"
        );
        // At least the genesis hour: the delay is read when a job is
        // cancelled, so a shorter one would also cut the node's window to
        // resolve jobs already funded (audit F-02). Raising it only waits longer.
        require(p.jobCancelDelay >= 1 hours && p.jobCancelDelay <= 7 days, "jobCancelDelay out of bounds");
        // At most 2M: the node sizes a resolution from its gas estimate
        // (settlement.ResolveJobs), which covers the whole stipend
        // (callbackGas). Sepolia's storage pricing put a callback storing an
        // answer at ~450k, past the genesis 300k.
        require(p.jobCallbackGas >= 50_000 && p.jobCallbackGas <= 2_000_000, "jobCallbackGas out of bounds");
        require(p.unbondPeriod >= 7 days && p.unbondPeriod <= 60 days, "unbondPeriod out of bounds");
        require(p.minerMinPriceUsdc >= 1 && p.minerMinPriceUsdc <= 1_000e6, "minerMinPriceUsdc out of bounds");
        require(p.validatorMinStakeUsd <= 10_000_000e6, "validatorMinStakeUsd out of bounds");
        require(uint256(p.validatorBps) + p.evaluatorBps <= 10_000, "revenue split above 100%");
        require(p.adapterBps >= 1 && p.adapterBps <= 10_000, "adapterBps out of bounds");
    }
}
