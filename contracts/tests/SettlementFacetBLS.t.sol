// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "../evm/facets/SettlementFacet.sol";
import "../evm/facets/ValidatorRegistryFacet.sol";
import "../evm/libraries/DiamondStorage.sol";
import "../evm/libraries/LibDiamond.sol";
import "../evm/test/SimpleERC20.sol";

/// End-to-end test of the real quorum path: register real validators with
/// real stake, sign whitepaper v2's Consensus_Message with pkg/crypto/bls,
/// aggregate, and submit, proving submitEpoch's bitmap, frozen active set and
/// message wiring actually require a genuine tau-of-N aggregate for exactly
/// one state, not just that the individual pieces (BLS.sol, the registry)
/// work in isolation.
///
/// Keys, proofs of possession and aggregate signatures are read from
/// pkg/crypto/bls/testvectors/submit_epoch.json, written by
/// `go test ./pkg/crypto/bls -run TestVectors -update`.
contract SettlementFacetBLSHarness is SettlementFacet, ValidatorRegistryFacet {
    function __setMachinaToken(address token) external {
        DiamondStorage.getStorage().machinaToken = token;
    }

    function __setOwner(address o) external {
        LibDiamond.setContractOwner(o);
    }

    /// Test-only: a seated member's profile gone, as withdraw left it before
    /// it refused a seated manager (audit D-R04). Kept to prove a dead seat
    /// cannot sign and moves no other member's bit.
    function __removeProfile(address manager) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        delete ds.operatorToManager[ds.validatorsByManager[manager].operatorKey];
        delete ds.validatorsByManager[manager];
        uint256 len = ds.validatorList.length;
        for (uint256 i = 0; i < len; i++) {
            if (ds.validatorList[i] == manager) {
                ds.validatorList[i] = ds.validatorList[len - 1];
                ds.validatorList.pop();
                break;
            }
        }
    }

    /// Test-only: what a diamond upgraded from before the frozen set looks
    /// like. Validators and their old active flags exist, but activeSet and
    /// validatorSetId were never written.
    function __clearFrozenSet() external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        delete ds.activeSet;
        ds.validatorSetId = bytes32(0);
    }

    /// Test-only shortcut: same as ValidatorRegistryHarness's version in
    /// ValidatorRegistryFacet.t.sol -- writes a synthetic validator profile
    /// directly into storage without needing a 5th real BLS keypair.
    function __fillDummyValidators(uint256 n, uint256 stakeEach) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        for (uint256 i = 0; i < n; i++) {
            address dummy = address(uint160(0xD000000 + i));
            ds.validatorsByManager[dummy] = DiamondStorage.ValidatorProfile({
                managerKey: dummy,
                operatorKey: address(uint160(0xE000000 + i)),
                blsPubkey: new bytes(256),
                stakedMachina: stakeEach,
                active: false
            });
            ds.operatorToManager[address(uint160(0xE000000 + i))] = dummy;
            ds.validatorList.push(dummy);
        }
    }
}

contract SettlementFacetBLSTest is Test {
    SettlementFacetBLSHarness internal harness;
    SimpleERC20 internal machina;
    string internal fx;

    address internal constant MANAGER_0 = address(0xCCC1);
    address internal constant MANAGER_1 = address(0xCCC2);
    address internal constant MANAGER_2 = address(0xCCC3);
    address internal constant MANAGER_3 = address(0xCCC4);
    address internal constant OPERATOR_0 = address(0xD001);
    address internal constant OPERATOR_1 = address(0xD002);
    address internal constant OPERATOR_2 = address(0xD003);
    address internal constant OPERATOR_3 = address(0xD004);

    // Must match pkg/crypto/bls/hashes_test.go, which signs these states.
    uint256 internal constant EPOCH_ID = 1;
    uint256 internal constant EPOCH_ID_2 = 2;
    bytes32 internal constant MERKLE_ROOT = bytes32(uint256(1));
    uint256 internal constant TOTAL_USDC = 1_000_000;

    uint256 internal constant BITS_012 = 7; // validators 0, 1, 2
    uint256 internal constant BITS_123 = 14; // validators 1, 2, 3

    function setUp() public {
        fx = vm.readFile("../pkg/crypto/bls/testvectors/submit_epoch.json");

        harness = new SettlementFacetBLSHarness();
        // The fixtures are signed for this exact address (it is part of
        // Validator_Set_ID), so the harness must land where Go expects it.
        assertEq(address(harness), vm.parseJsonAddress(fx, ".diamond"), "harness moved: regenerate the fixtures");

        machina = new SimpleERC20("Stake", "STK", 18);
        harness.__setMachinaToken(address(machina));

        harness.__setOwner(address(this));
        harness.setSettlementOracle(address(this)); // the owner no longer submits as itself
        harness.setValidatorRegistrationOpen(true);

        _registerValidator(MANAGER_0, OPERATOR_0, 0);
        _registerValidator(MANAGER_1, OPERATOR_1, 1);
        _registerValidator(MANAGER_2, OPERATOR_2, 2);
        _registerValidator(MANAGER_3, OPERATOR_3, 3);

        // Only MANAGER_0 (the first registrant) activates immediately via
        // the bootstrap exception -- MANAGER_1..3 register into a
        // non-empty list and stay pending. This file's tests assume all 4
        // are in the frozen set (a real quorum scenario), so simulate one
        // epoch boundary here to reach that starting state.
        vm.prank(address(harness));
        harness.recomputeActiveSet();
    }

    function _registerValidator(address manager, address operator, uint256 i) internal {
        string memory idx = vm.toString(i);
        bytes memory pubkey = vm.parseJsonBytes(fx, string.concat(".pubkeys[", idx, "]"));
        bytes memory popSig = vm.parseJsonBytes(fx, string.concat(".pop_sigs[", idx, "]"));
        machina.mint(manager, 100 ether);
        vm.prank(operator);
        harness.approveOperatorManager(manager);
        vm.startPrank(manager);
        machina.approve(address(harness), 100 ether);
        harness.registerValidatorProfile(operator, pubkey, popSig, 100 ether);
        vm.stopPrank();
    }

    function _sig(string memory name) internal view returns (bytes memory) {
        return vm.parseJsonBytes(fx, string.concat(".", name));
    }

    function _word(string memory name) internal view returns (bytes32) {
        return vm.parseJsonBytes32(fx, string.concat(".", name));
    }

    /// The empty ledger root the fixtures sign, cut off at forge's default
    /// block.timestamp (fixtureLedgerCutoff in hashes_test.go).
    function _ledger() internal pure returns (LibLedger.Header memory h) {
        h.cutoff = 1;
    }

    /// Unbonds and withdraws a frozen-set member mid-period, with no epoch
    /// boundary in between.
    /// A member leaves mid-period. withdraw refuses while it holds a seat
    /// (D-R04), so the departure is written directly, as it once happened.
    function _withdrawMidPeriod(address manager) internal {
        vm.prank(manager);
        harness.initiateUnbond();
        vm.warp(block.timestamp + 21 days);
        vm.prank(manager);
        vm.expectRevert("still in the active set until the next recompute");
        harness.withdraw();
        harness.__removeProfile(manager);
        vm.warp(_ledger().cutoff); // back to the signed ledger root's cutoff
    }

    function test_ValidatorSetIdMatchesGo() public view {
        // Go packs keccak256(abi.encode(chainid, diamond, managers)) with
        // go-ethereum's abi.Arguments; the registry computes it on-chain.
        assertEq(harness.validatorSetId(), _word("set_id_4"), "Validator_Set_ID encoding drifted from Go");
    }

    function test_TauIsThreeAtFourValidators() public view {
        // floor(2 * 4 / 3) + 1 = 3, matching the fixtures' 3-of-4 signers.
        assertEq(harness.tau(), 3);
    }

    function test_SubmitEpochWithThreeOfFourSucceeds() public {
        harness.submitEpoch(EPOCH_ID, MERKLE_ROOT, _sig("sig_012_seq1"), BITS_012, TOTAL_USDC, _ledger());
        assertTrue(harness.epochSettled(EPOCH_ID));
        assertEq(harness.stateSequence(), 1, "State_Sequence must advance by exactly one");
        // The chain tip is now exactly the Protocol_State_Root the quorum signed.
        assertEq(harness.latestBlockHash(), _word("root_1"), "tip is not the signed Protocol_State_Root");
    }

    function test_SubmitEpochRejectsSignatureForAnotherSequence() public {
        // This submission creates State_Sequence 1. The same signers over the
        // same state, but for sequence 0 (n) or 2 (n+2), must not count.
        vm.expectRevert("BLS aggregate verification failed");
        harness.submitEpoch(EPOCH_ID, MERKLE_ROOT, _sig("sig_012_seq0"), BITS_012, TOTAL_USDC, _ledger());

        vm.expectRevert("BLS aggregate verification failed");
        harness.submitEpoch(EPOCH_ID, MERKLE_ROOT, _sig("sig_012_seq2"), BITS_012, TOTAL_USDC, _ledger());
    }

    function test_SubmitEpochRejectsSignatureFromAnotherChain() public {
        // The fixtures are signed on chain 31337. The same validators, set and
        // state replayed on mainnet must not verify: block.chainid is in the
        // signed message.
        vm.chainId(1);
        vm.expectRevert("BLS aggregate verification failed");
        harness.submitEpoch(EPOCH_ID, MERKLE_ROOT, _sig("sig_012_seq1"), BITS_012, TOTAL_USDC, _ledger());
    }

    function test_SubmitEpochRejectsOldSetAfterBoundary() public {
        // MANAGER_3 unbonds, so the boundary at epoch 1 freezes a new,
        // three-member set for epoch 2.
        vm.prank(MANAGER_3);
        harness.initiateUnbond();
        harness.submitEpoch(EPOCH_ID, MERKLE_ROOT, _sig("sig_012_seq1"), BITS_012, TOTAL_USDC, _ledger());
        assertEq(harness.validatorSetId(), _word("set_id_3"), "the boundary did not freeze the new set");

        // Same signers, sequence and state, signed for the old set: rejected.
        vm.expectRevert("BLS aggregate verification failed");
        harness.submitEpoch(
            EPOCH_ID_2, MERKLE_ROOT, _sig("sig_012_epoch2_set4"), BITS_012, TOTAL_USDC, _ledger()
        );

        // Signed for the new set: accepted.
        harness.submitEpoch(
            EPOCH_ID_2, MERKLE_ROOT, _sig("sig_012_epoch2_set3"), BITS_012, TOTAL_USDC, _ledger()
        );
        assertEq(harness.stateSequence(), 2);
        assertEq(harness.latestBlockHash(), _word("root_2"));
    }

    function test_SubmitEpochRejectsOutOfRangeBitmapBits() public {
        // The frozen set has 4 members (bits 0-3 valid). Bit 4 doesn't map
        // to any validator, so _popcount would inflate signerCount past
        // tau() without a corresponding real signer to fill
        // selectedPubkeys, must be rejected outright, not silently
        // undercounted or left to fail confusingly inside verifyAggregate.
        uint256 bitmapWithPhantomBit = BITS_012 | (1 << 4);
        vm.expectRevert("signerBitmap has out-of-range bits");
        harness.submitEpoch(EPOCH_ID, MERKLE_ROOT, _sig("sig_012_seq1"), bitmapWithPhantomBit, TOTAL_USDC, _ledger());
    }

    function test_SubmitEpochBelowQuorumReverts() public {
        // Only 2 of 4 claimed (bits 0,1 = 3), below tau=3. Rejected before
        // the signature is even looked at.
        vm.expectRevert("below quorum threshold");
        harness.submitEpoch(EPOCH_ID, MERKLE_ROOT, _sig("sig_012_seq1"), 3, TOTAL_USDC, _ledger());
    }

    function test_SubmitEpochRejectsWithdrawnMemberBit() public {
        _withdrawMidPeriod(MANAGER_0);

        // The seat stays, so no other bit moves, but it can no longer sign.
        address[] memory active = harness.getActiveValidators();
        assertEq(active.length, 4, "a withdrawal must not shrink the frozen set mid-period");
        assertEq(active[0], address(0), "a departed seat must read as address(0)");
        (, bool found) = harness.indexOf(MANAGER_0);
        assertFalse(found, "a departed member has no bit to sign with");

        vm.expectRevert("bitmap selects inactive validator");
        harness.submitEpoch(EPOCH_ID, MERKLE_ROOT, _sig("sig_012_seq1"), BITS_012, TOTAL_USDC, _ledger());
    }

    function test_SubmitEpochSwapRemoveMovesNoBit() public {
        // withdraw() swap-removes validatorList: MANAGER_3 moves from the end
        // to index 0. Bits used to index validatorList, so bit 3 would now
        // be out of range and MANAGER_3's signature would count for nobody.
        _withdrawMidPeriod(MANAGER_0);

        (uint256 idx, bool found) = harness.indexOf(OPERATOR_3);
        assertTrue(found);
        assertEq(idx, 3, "MANAGER_3 must keep bit 3 until the next boundary");

        harness.submitEpoch(EPOCH_ID, MERKLE_ROOT, _sig("sig_123_seq1"), BITS_123, TOTAL_USDC, _ledger());
        assertTrue(harness.epochSettled(EPOCH_ID));
    }

    /// The recovery in docs/troubleshooting.md, "Every submitEpoch fails after
    /// upgrading an existing diamond". If the recompute or bootstrap logic
    /// changes, this is what says whether those steps still work.
    function test_UpgradedDiamondRecoversWithOneBypassedEpoch() public {
        harness.__clearFrozenSet();

        // The symptoms the doc lists.
        assertTrue(harness.isActiveValidator(OPERATOR_0), "old active flags survive the upgrade");
        (, bool found) = harness.indexOf(OPERATOR_0);
        assertFalse(found, "no seat, so a node with a BLS key never sends a submission");
        assertEq(harness.getActiveValidators().length, 0);
        assertEq(harness.validatorSetId(), bytes32(0));
        vm.expectRevert("below quorum threshold");
        harness.submitEpoch(EPOCH_ID, MERKLE_ROOT, hex"", 0, TOTAL_USDC, _ledger());
        vm.expectRevert("signerBitmap has out-of-range bits");
        harness.submitEpoch(EPOCH_ID, MERKLE_ROOT, _sig("sig_012_seq1"), BITS_012, TOTAL_USDC, _ledger());

        // Steps 1-2: epoch bypass on, job flag unchanged, one unsigned epoch.
        harness.setBLSBypass(true, false);
        harness.submitEpoch(EPOCH_ID, MERKLE_ROOT, hex"", 0, TOTAL_USDC, _ledger());

        // Step 3: the set is back, and the node has its bit.
        assertEq(harness.validatorSetId(), _word("set_id_4"), "the bypassed epoch did not rebuild the set");
        (uint256 idx, bool foundNow) = harness.indexOf(OPERATOR_0);
        assertTrue(foundNow);
        assertEq(idx, 0);

        // Step 4: bypass off, and the next epoch settles with real signatures.
        harness.setBLSBypass(false, false);
        harness.submitEpoch(
            EPOCH_ID_2, MERKLE_ROOT, _sig("sig_012_epoch2_set4"), BITS_012, TOTAL_USDC, _ledger()
        );
        assertEq(harness.stateSequence(), 2);
        assertEq(harness.latestBlockHash(), _word("root_2"));
    }

    function test_SubmitEpochWithBypassEnabledSkipsVerification() public {
        harness.setBLSBypass(true, false);
        // No real signature needed at all once bypass is on.
        harness.submitEpoch(EPOCH_ID, MERKLE_ROOT, hex"", 0, TOTAL_USDC, _ledger());
        assertTrue(harness.epochSettled(EPOCH_ID));
    }

    function test_SubmitEpochActivatesAPendingValidator() public {
        // A real 5th registration needs its own real BLS keypair (PoP is
        // bound to keccak256(manager)). __fillDummyValidators is the
        // simplest way to add a 5th registrant, staked and pending,
        // without generating one.
        harness.__fillDummyValidators(1, 100 ether);

        assertFalse(harness.isActiveValidator(address(0xD000000)), "newly registered validator must not be active before the next epoch boundary");

        harness.setBLSBypass(true, false);
        harness.submitEpoch(EPOCH_ID, MERKLE_ROOT, hex"", 0, TOTAL_USDC, _ledger());

        assertTrue(harness.isActiveValidator(address(0xD000000)), "submitEpoch should have triggered recomputeActiveSet, activating the pending validator");
        assertEq(harness.getActiveValidators().length, 5, "the next period's frozen set should include it");
    }
}
