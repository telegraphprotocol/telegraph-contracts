// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./AdvBase.sol";

/// An outsider registers an intent name before the admin adds it. The admin's
/// addIntent must take the intent over: the outsider stops being its creator
/// (so cannot retire it) and gets the registration bond back.
contract IntentHijackTest is AdvBase {
    string internal constant NAME = "FX_NOW_EUR"; // public in script/intents/fx_now.json
    string internal constant REAL = "Query asks for the live USD/EUR mid-market rate.";
    address internal miner = address(0x3133);

    function setUp() public override {
        super.setUp();
        _fund(attacker, 10 * USDC);
        _fund(victim, 100 * USDC);
        _fund(miner, 100 * USDC);
    }

    function _squat() internal {
        LibIntentCatalog.Spec memory junk = _fxEurSpec();
        junk.questionKeys[0] = "JUNK";
        vm.prank(attacker);
        IntentCatalogFacet(diamond).registerIntent(NAME, "junk", junk);
    }

    function _adminAdds() internal {
        vm.prank(owner);
        IntentCatalogFacet(diamond).addIntent(NAME, REAL, _fxEurSpec());
    }

    function test_adminAddRemovesOutsiderAsCreator() public {
        _squat();
        (address before_,) = IntentCatalogFacet(diamond).getIntentCreator(NAME);
        assertEq(before_, attacker);
        _adminAdds();
        (address creator, uint256 bond) = IntentCatalogFacet(diamond).getIntentCreator(NAME);
        assertEq(creator, address(0), "creator cleared");
        assertEq(bond, 0, "creator bond cleared");
    }

    function test_outsiderCannotRetireAdminIntent() public {
        _squat();
        _adminAdds();
        vm.prank(miner);
        MinerRegistryFacet(diamond).registerMiner("https://m/y.yaml", keccak256("y"), miner, 10_000, _intents(NAME));

        vm.warp(vm.getBlockTimestamp() + 6 days);
        vm.prank(attacker);
        vm.expectRevert("IntentCatalog: not your intent");
        IntentCatalogFacet(diamond).retireIntent(NAME);

        assertTrue(MinerRegistryFacet(diamond).isCanonicalIntent(NAME));
        assertEq(MinerRegistryFacet(diamond).getIntentDescription(NAME), REAL);
        OnChainData memory none;
        vm.prank(victim);
        JobFacet(diamond).createJob(keccak256(bytes(NAME)), none, address(0));
    }

    /// The squatter is not out of pocket: the bond is released when the admin takes over.
    function test_squatterBondReleasedOnAdminAdd() public {
        uint256 start = usdc.balanceOf(attacker);
        _squat();
        assertLt(usdc.balanceOf(attacker), start, "bond posted");
        _adminAdds();
        vm.warp(vm.getBlockTimestamp() + 2 days);
        vm.prank(attacker);
        MinerRegistryFacet(diamond).withdrawMinerBond();
        assertEq(usdc.balanceOf(attacker), start, "bond refunded");
    }

    /// A front-run re-squat after a removal is cleared by the next add too.
    event MinerBondReleased(address indexed miner, uint256 usdc, uint64 unlockAt);

    /// The release is logged, as removeIntent logs it, so indexers see the USDC to withdraw.
    function test_takeoverLogsTheBondRelease() public {
        _squat();
        (, uint256 bond) = IntentCatalogFacet(diamond).getIntentCreator(NAME);
        uint64 unlockAt = uint64(vm.getBlockTimestamp()) + MinerRegistryFacet(diamond).minerBondParams().releaseDelay;
        vm.expectEmit(true, false, false, true, diamond);
        emit MinerBondReleased(attacker, bond, unlockAt);
        _adminAdds();
    }

    function test_reAddAfterRetireIsSafe() public {
        _squat();
        vm.prank(attacker);
        IntentCatalogFacet(diamond).retireIntent(NAME);
        _squat();
        _adminAdds();
        vm.prank(attacker);
        vm.expectRevert("IntentCatalog: not your intent");
        IntentCatalogFacet(diamond).retireIntent(NAME);
        assertTrue(MinerRegistryFacet(diamond).isCanonicalIntent(NAME));
    }

    /// An intent the admin adds with no outside creator is unchanged by the add (and re-adding it is a no-op).
    function test_adminAddWithoutCreatorUnaffected() public {
        _adminAdds();
        _adminAdds();
        (address creator, uint256 bond) = IntentCatalogFacet(diamond).getIntentCreator(NAME);
        assertEq(creator, address(0));
        assertEq(bond, 0);
        assertTrue(MinerRegistryFacet(diamond).isCanonicalIntent(NAME));
    }

    /// A creator's own intent stays theirs until the admin touches it.
    function test_creatorKeepsIntentUntilAdminAdds() public {
        _squat();
        (address creator,) = IntentCatalogFacet(diamond).getIntentCreator(NAME);
        assertEq(creator, attacker);
        vm.prank(attacker);
        IntentCatalogFacet(diamond).retireIntent(NAME);
        assertFalse(MinerRegistryFacet(diamond).isCanonicalIntent(NAME));
    }
}
