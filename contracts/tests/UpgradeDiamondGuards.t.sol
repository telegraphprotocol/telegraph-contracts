// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import "forge-std/Test.sol";
import "../script/UpgradeDiamond.s.sol";
import "../script/UpgradeFacet.s.sol";

contract UpgradeGuardHarness is UpgradeDiamond {
    function fresh(address admin) external returns (address) {
        bytes memory init = abi.encodeWithSelector(
            AdminFacet.initializeDiamond.selector, "Ethereum", 1, "Telegraph", "MSG", address(0), 0
        );
        return _deployDiamond(_deployFacetsAndBuildCuts(), admin, init);
    }
}

/// The old EscrowFacet's view.
contract OldEscrowMock {
    function totalEscrowed() external pure returns (uint256) {
        return 0;
    }
}

/// JobFacet.jobCount on a diamond that has jobs.
contract OldJobsMock {
    function jobCount() external pure returns (uint256) {
        return 1;
    }
}

/// A WebSocketFacet from before #320: it still has recordDelivery.
contract OldWebSocketFacet {
    function recordDelivery(address, uint256, bytes32) external {}

    function isBlacklisted(address) external pure returns (bool) {
        return false;
    }
}

/// UpgradeDiamond refuses a diamond these facets would corrupt (review 11-16:
/// these refusals had no test, and a ledger diamond from before #320 passed).
contract UpgradeDiamondGuardsTest is Test {
    UpgradeGuardHarness internal g;
    address internal d;

    function setUp() public {
        g = new UpgradeGuardHarness();
        d = g.fresh(address(this));
    }

    function _cut(address facet, IDiamondCut.FacetCutAction action, bytes4 sel) internal {
        IDiamondCut.FacetCut[] memory c = new IDiamondCut.FacetCut[](1);
        bytes4[] memory s = new bytes4[](1);
        s[0] = sel;
        c[0] = IDiamondCut.FacetCut(facet, action, s);
        IDiamondCut(d).diamondCut(c, address(0), "");
    }

    function test_aCurrentDiamondPasses() public view {
        g.refuseUnsafe(d);
    }

    /// Audit L10: removing diamondCut would freeze upgrades for good.
    function test_diamondCutCannotBeRemoved() public {
        vm.expectRevert("LibDiamondCut: Can't remove diamondCut");
        _cut(address(0), IDiamondCut.FacetCutAction.Remove, IDiamondCut.diamondCut.selector);
    }

    /// Replacing it (a new AdminFacet) still works, and the new one cuts.
    function test_diamondCutCanBeReplaced() public {
        _cut(address(new AdminFacet()), IDiamondCut.FacetCutAction.Replace, IDiamondCut.diamondCut.selector);
        _cut(address(new AdminFacet()), IDiamondCut.FacetCutAction.Replace, IDiamondCut.diamondCut.selector);
    }

    function test_refusesAnAuthLibDiamond() public {
        _cut(address(0), IDiamondCut.FacetCutAction.Remove, AdminFacet.pendingOwner.selector);
        vm.expectRevert("UpgradeDiamond: an AuthLib diamond; never cut these facets into it");
        g.refuseUnsafe(d);
    }

    function test_refusesAnOldEscrowDiamond() public {
        _cut(address(new OldEscrowMock()), IDiamondCut.FacetCutAction.Add, OldEscrowMock.totalEscrowed.selector);
        vm.expectRevert("UpgradeDiamond: not a ledger diamond (old escrow); redeploy fresh");
        g.refuseUnsafe(d);
    }

    function test_refusesADiamondWithoutTheLedger() public {
        _cut(address(0), IDiamondCut.FacetCutAction.Remove, LedgerFacet.activeLedgerRoot.selector);
        vm.expectRevert("UpgradeDiamond: not a ledger diamond (old escrow); redeploy fresh");
        g.refuseUnsafe(d);
    }

    function test_refusesJobsInTheOldLayout() public {
        _cut(address(0), IDiamondCut.FacetCutAction.Remove, JobFacet.jobRingSize.selector);
        g.refuseUnsafe(d); // no jobs: nothing to strand
        _cut(address(new OldJobsMock()), IDiamondCut.FacetCutAction.Replace, JobFacet.jobCount.selector);
        vm.expectRevert("UpgradeDiamond: jobs exist in the old record layout; redeploy fresh");
        g.refuseUnsafe(d);
    }

    function test_refusesALedgerDiamondFromBefore320() public {
        _cut(address(new OldWebSocketFacet()), IDiamondCut.FacetCutAction.Replace, WebSocketFacet.isBlacklisted.selector);
        vm.expectRevert("UpgradeDiamond: a ledger diamond from before #320 (old storage layout); redeploy fresh");
        g.refuseUnsafe(d);
    }

    /// No WebSocketFacet routed reads as no code: refused, not passed.
    function test_refusesADiamondWithoutTheWebSocketFacet() public {
        _cut(address(0), IDiamondCut.FacetCutAction.Remove, WebSocketFacet.isBlacklisted.selector);
        vm.expectRevert("UpgradeDiamond: a ledger diamond from before #320 (old storage layout); redeploy fresh");
        g.refuseUnsafe(d);
    }

    /// A SAFE that is not the owner stops the run before any facet is deployed.
    function test_wrongSafeStopsBeforeDeploying() public {
        vm.setEnv("DIAMOND_ADDRESS", vm.toString(d));
        vm.setEnv("DRY_RUN", "true");
        vm.setEnv("SAFE", vm.toString(address(0xBEEF)));
        vm.expectRevert("UpgradeDiamond: SAFE is not the diamond's owner");
        g.upgrade();
        vm.setEnv("SAFE", vm.toString(address(0)));
    }

    /// upgrade() runs these checks before anything else, in a dry run too.
    function test_upgradeRunsTheChecksFirst() public {
        _cut(address(new OldWebSocketFacet()), IDiamondCut.FacetCutAction.Replace, WebSocketFacet.isBlacklisted.selector);
        vm.setEnv("DIAMOND_ADDRESS", vm.toString(d));
        vm.setEnv("DRY_RUN", "true");
        vm.expectRevert("UpgradeDiamond: a ledger diamond from before #320 (old storage layout); redeploy fresh");
        g.upgrade();
    }
}

contract UpgradeFacetHarness is UpgradeFacet {
    function writeSafeCut(address diamond, address safe, string memory file, bytes memory cutData) external {
        _writeSafeCut(diamond, safe, file, cutData);
    }
}

/// UpgradeFacet's Safe mode and selector list (review 11-16).
contract UpgradeFacetSafeTest is Test {
    UpgradeFacetHarness internal u;
    address internal d;

    function setUp() public {
        d = new UpgradeGuardHarness().fresh(address(this));
        u = new UpgradeFacetHarness();
    }

    /// One facet can misread old storage too: UpgradeFacet runs the same refusals first.
    function test_upgradeFacetRefusesADiamondFromBefore320() public {
        IDiamondCut.FacetCut[] memory c = new IDiamondCut.FacetCut[](1);
        bytes4[] memory sels = new bytes4[](1);
        sels[0] = WebSocketFacet.isBlacklisted.selector;
        c[0] = IDiamondCut.FacetCut(address(new OldWebSocketFacet()), IDiamondCut.FacetCutAction.Replace, sels);
        IDiamondCut(d).diamondCut(c, address(0), "");
        vm.setEnv("DIAMOND_ADDRESS", vm.toString(d));
        vm.expectRevert("UpgradeDiamond: a ledger diamond from before #320 (old storage layout); redeploy fresh");
        u.run();
    }

    function test_selectorsAreTrimmedAndFourBytes() public view {
        bytes4[] memory s = u.parseSelectors("0x12345678, 0x87654321");
        assertEq(s.length, 2);
        assertEq(s[0], bytes4(0x12345678));
        assertEq(s[1], bytes4(0x87654321));
    }

    function test_aSelectorOfAnotherLengthReverts() public {
        vm.expectRevert(bytes("UpgradeFacet: not a 4-byte selector: 0x123456"));
        u.parseSelectors("0x123456");
        vm.expectRevert(bytes("UpgradeFacet: not a 4-byte selector: 0x1234567890"));
        u.parseSelectors("0x1234567890");
    }

    function test_safeFileGoesWhereSafeTxFileSays() public {
        string memory file = "out/upgrade-facet-test/sub/facet.json";
        u.writeSafeCut(d, address(this), file, hex"1f931c1c");
        assertTrue(vm.exists(file));
        vm.removeDir("out/upgrade-facet-test", true);
    }

    function test_aSafeThatIsNotTheOwnerWritesNothing() public {
        if (vm.exists("out/upgrade-facet-test2")) vm.removeDir("out/upgrade-facet-test2", true); // left by an aborted run
        vm.expectRevert("UpgradeFacet: SAFE is not the diamond's owner");
        u.writeSafeCut(d, address(0xBEEF), "out/upgrade-facet-test2/facet.json", hex"1f931c1c");
        assertFalse(vm.exists("out/upgrade-facet-test2/facet.json"));
    }
}
