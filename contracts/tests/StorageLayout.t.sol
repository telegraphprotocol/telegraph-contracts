// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "../evm/libraries/LibDiamond.sol";
import "../evm/libraries/DiamondStorage.sol";
import "../evm/libraries/LibParams.sol";
import "../evm/libraries/LibPause.sol";
import "../evm/libraries/LibProtocolFees.sol";
import "../evm/libraries/LibWasmIndex.sol";
import "../evm/libraries/LibSettlementPace.sol";
import "../evm/libraries/LibEntitlement.sol";
import "../evm/libraries/LibRegistrationAuth.sol";
import "../evm/libraries/LibEpochMeta.sol";
import "../evm/libraries/LibJobRing.sol";
import "../evm/libraries/LibIntentCatalog.sol";
import "../evm/libraries/LibMinerBond.sol";
import "../evm/libraries/LibRevenue.sol";
import "../evm/libraries/LibGasRefund.sol";
import "../evm/libraries/LibValidatorHandoffOps.sol";
import "../evm/libraries/LibMinerIndex.sol";
import "../evm/libraries/LibLedger.sol";
import "../evm/libraries/LibEscrowBond.sol";
import "../evm/libraries/LibBounds.sol";
import "../evm/libraries/LibRootAttest.sol";
import "../evm/libraries/LibValidatorSeat.sol";

/// Every diamond storage namespace as a state variable, so that
/// `forge inspect` prints all their layouts. CI holds them to
/// tests/storage-layout.json (scripts/mainnet/check-storage-layout.py): a
/// member is only ever appended. A new namespace goes here too.
contract StorageLayoutHarness {
    LibDiamond.DiamondStorage internal diamond;
    DiamondStorage.AppStorage internal app;
    LibParams.Layout internal params;
    LibPause.Layout internal pause;
    LibProtocolFees.Layout internal protocolFees;
    LibWasmIndex.Layout internal wasmIndex;
    LibSettlementPace.Layout internal settlementPace;
    LibEntitlement.Layout internal entitlement;
    LibRegistrationAuth.Layout internal registrationAuth;
    LibEpochMeta.Layout internal epochMeta;
    LibJobRing.Layout internal jobRing;
    LibIntentCatalog.Layout internal intentCatalog;
    LibMinerBond.Layout internal minerBond;
    LibRevenue.Layout internal revenue;
    LibGasRefund.Layout internal gasRefund;
    LibValidatorHandoffOps.Handoff internal handoff;
    LibValidatorHandoffOps.Descriptions internal descriptions;
    LibMinerIndex.Layout internal minerIndex;
    LibLedger.Layout internal ledger;
    LibEscrowBond.Layout internal escrowBond;
    LibBounds.Layout internal bounds;
    LibRootAttest.Layout internal rootAttest;
    LibValidatorSeat.Layout internal validatorSeat;
}

/// AUDIT section 6: the namespaces never share a base slot, and the structs
/// that sit in a fixed array or before other fields keep their size.
contract StorageLayoutTest is Test {
    DiamondStorage.Job[2] internal jobs;
    LibMinerBond.Params[2] internal bondParams;
    LibEntitlement.Roots[2] internal roots;
    LibRevenue.Period[2] internal periods;
    LibRevenue.QueuedJob[2] internal queued;

    function test_namespacesAreDistinct() public pure {
        bytes32[24] memory p = [
            LibDiamond.DIAMOND_STORAGE_POSITION,
            DiamondStorage.DIAMOND_STORAGE_POSITION,
            LibParams.POSITION,
            LibPause.POSITION,
            LibProtocolFees.POSITION,
            LibWasmIndex.POSITION,
            LibSettlementPace.POSITION,
            LibEntitlement.POSITION,
            LibRegistrationAuth.POSITION,
            LibEpochMeta.POSITION,
            LibJobRing.SLOT,
            LibIntentCatalog.POSITION,
            LibMinerBond.POSITION,
            LibRevenue.POSITION,
            LibGasRefund.POSITION,
            keccak256("telegraph.validator.manager-handoff.v1"), // LibValidatorHandoffOps (private)
            keccak256("telegraph.validator.description.v1"), // LibValidatorHandoffOps (private)
            LibMinerIndex.POSITION,
            LibLedger.POSITION,
            keccak256("telegraph.adminimport.v1"), // AdminImportFacet (internal)
            LibEscrowBond.POSITION,
            LibBounds.POSITION,
            LibRootAttest.POSITION,
            LibValidatorSeat.POSITION
        ];
        for (uint256 i = 0; i < p.length; i++) {
            for (uint256 j = 0; j < i; j++) {
                assertTrue(p[i] != p[j], "two namespaces share a slot");
            }
        }
    }

    /// FROZEN (AUDIT rule 3): growing one shifts every field after it.
    function test_frozenStructSizes() public view {
        uint256 a;
        uint256 b;
        DiamondStorage.Job storage j0 = jobs[0];
        DiamondStorage.Job storage j1 = jobs[1];
        assembly {
            a := j0.slot
            b := j1.slot
        }
        assertEq(b - a, 4, "Job (LibJobRing.ring is Job[SIZE])");
        LibMinerBond.Params storage p0 = bondParams[0];
        LibMinerBond.Params storage p1 = bondParams[1];
        assembly {
            a := p0.slot
            b := p1.slot
        }
        assertEq(b - a, 1, "LibMinerBond.Params (mappings follow it)");
        LibEntitlement.Roots storage r0 = roots[0];
        LibEntitlement.Roots storage r1 = roots[1];
        assembly {
            a := r0.slot
            b := r1.slot
        }
        assertEq(b - a, 8, "LibEntitlement.Roots (fields follow it)");
        LibRevenue.Period storage e0 = periods[0];
        LibRevenue.Period storage e1 = periods[1];
        assembly {
            a := e0.slot
            b := e1.slot
        }
        assertEq(b - a, 1, "LibRevenue.Period (an array element)");
        LibRevenue.QueuedJob storage q0 = queued[0];
        LibRevenue.QueuedJob storage q1 = queued[1];
        assembly {
            a := q0.slot
            b := q1.slot
        }
        assertEq(b - a, 1, "LibRevenue.QueuedJob (an array element)");
    }
}
