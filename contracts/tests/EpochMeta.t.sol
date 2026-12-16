// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./FlywheelFixture.sol";
import "../evm/libraries/LibEpochMeta.sol";

/// Writes an epoch the way a diamond settled it before LibEpochMeta.
contract LegacyEpochFacet {
    function writeLegacyEpoch(uint256 epochId, bytes32 root, uint256 total, uint256 net, uint256 seq) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        ds.epochMerkleRoot[epochId] = root;
        ds.epochTotalUSDC[epochId] = total;
        ds.epochNetUSDC[epochId] = net;
        ds.epochSettled[epochId] = true;
        ds.epochStateSequence[epochId] = seq;
        ds.stateSequence = seq;
    }
}

contract EpochMetaTest is FlywheelFixture {
    function setUp() public override {
        super.setUp();
        bytes4[] memory sel = new bytes4[](1);
        sel[0] = LegacyEpochFacet.writeLegacyEpoch.selector;
        IDiamondCut.FacetCut[] memory cuts = new IDiamondCut.FacetCut[](1);
        cuts[0] = IDiamondCut.FacetCut(address(new LegacyEpochFacet()), IDiamondCut.FacetCutAction.Add, sel);
        IDiamondCut(diamond).diamondCut(cuts, address(0), "");
    }

    function test_epochMeta_newEpochReadsBack() public {
        _deposit(10 * USDC);
        _settle(1, LibEntitlement.protocolStateRoot(_emptyRoots()), 10 * USDC);
        SettlementFacet s = SettlementFacet(diamond);
        assertTrue(s.epochSettled(1));
        assertFalse(s.epochSettled(2));
        assertEq(s.epochTotalUSDC(1), 10 * USDC);
        assertEq(s.epochNetUSDC(1), 10 * USDC, "what was collected");
        assertEq(s.stateSequence(), 1);
    }

    /// A diamond upgraded mid-life: an epoch settled under the old layout is
    /// still settled, still readable, and still cannot be submitted again.
    function test_epochMeta_legacyEpochKeepsItsGuardAndValues() public {
        bytes32 root = LibEntitlement.protocolStateRoot(_emptyRoots());
        LegacyEpochFacet(diamond).writeLegacyEpoch(1, root, 7 * USDC, 6 * USDC, 1);
        SettlementFacet s = SettlementFacet(diamond);
        assertTrue(s.epochSettled(1));
        assertEq(s.epochTotalUSDC(1), 7 * USDC);
        assertEq(s.epochNetUSDC(1), 6 * USDC);

        vm.prank(keeper);
        vm.expectRevert("already settled");
        s.submitEpoch(1, root, hex"", 0, 0, _emptyHeader());

        // Roots publish against the legacy epoch's root and sequence.
        EntitlementFacet(diamond).publishEntitlementRoots(1, _emptyRoots());

        // The next epoch chains on in the new layout.
        _settle(2, root, 0);
        assertTrue(s.epochSettled(2));
        assertEq(s.stateSequence(), 2);
    }

    function test_epochMeta_newEpochCannotBeSubmittedTwice() public {
        _settle(1, bytes32(uint256(1)), 0);
        vm.prank(keeper);
        vm.expectRevert("already settled");
        SettlementFacet(diamond).submitEpoch(1, bytes32(uint256(1)), hex"", 0, 0, _emptyHeader());
    }

    /// A total too large for the packed slot reverts instead of being truncated.
    function test_epochMeta_totalTooLargeReverts() public {
        vm.prank(keeper);
        vm.expectRevert("epoch total too large");
        SettlementFacet(diamond).submitEpoch(
            1, bytes32(uint256(1)), hex"", 0, uint256(type(uint96).max) + 1, _emptyHeader()
        );
        assertFalse(SettlementFacet(diamond).epochSettled(1));
    }
}
