// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Script.sol";
import "forge-std/console.sol";
import "../evm/libraries/LibLedger.sol";
import "../evm/libraries/LibLedgerProof.sol";

interface ILedger {
    function depositUSDC(uint256 amount) external;
    function activeLedgerRoot() external view returns (LibLedger.Root memory);
}

interface ISettle {
    function submitEpoch(
        uint256 epochId, bytes32 merkleRoot, bytes calldata aggSig,
        uint256 signerBitmap, uint256 totalUSDC, LibLedger.Header calldata ledger
    ) external;
}

interface IToken {
    function mint(address to, uint256 amount) external;
    function approve(address spender, uint256 amount) external returns (bool);
}

/// Does the BLS gate actually stop an unauthorized epoch submission?
/// Verification is mandatory by default (blsBypassEpochEnabled starts
/// false, and this probe never calls setBLSBypass), so it submits directly
/// from an outsider with a zero-length signature and a zero signer bitmap.
contract BLSBypassProbe is Script {
    address constant DIAMOND = 0xc6e7DF5E7b4f2A278906862b61205850344D4e7d;
    address constant USDC    = 0xa85233C63b9Ee964Add6F2cffe00Fd84eb32338f;

    uint256 constant AGENT_PK    = 0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d; // anvil #1
    uint256 constant OUTSIDER_PK = 0x8b3a350cf5c34c9194ca85829a2df0ec3153be0318b5e2d3348e872092edffba; // anvil #5

    function run() external {
        address agent = vm.addr(AGENT_PK);

        // ── Agent deposits ────────────────────────────────────────────────
        vm.startBroadcast(AGENT_PK);
        IToken(USDC).mint(agent, 500e6);
        IToken(USDC).approve(DIAMOND, 500e6);
        ILedger(DIAMOND).depositUSDC(500e6);
        vm.stopBroadcast();
        console.log("active root charged before:", ILedger(DIAMOND).activeLedgerRoot().charged);

        // A ledger root charging the agent's whole deposit.
        LibLedger.Header memory ded;
        ded.tree = LibLedgerProof.nodeHash(LibLedgerProof.leafHash(agent, 500e6, 0), 500e6, 0, bytes32(0), 0, 0);
        ded.charged = 500e6;
        ded.count = 1;
        ded.cutoff = uint32(block.timestamp);

        // ── Attempt 1: outsider submits with a 0-length signature, 0 signers ──
        vm.startBroadcast(OUTSIDER_PK);
        try ISettle(DIAMOND).submitEpoch(block.timestamp, bytes32(uint256(1)), "", 0, 500e6, ded) {
            console.log(">>> ACCEPTED with EMPTY signature while BLS is enabled");
        } catch Error(string memory reason) {
            console.log(">>> rejected (empty sig):", reason);
        } catch {
            console.log(">>> rejected (empty sig): no reason");
        }
        vm.stopBroadcast();
        console.log("active root charged after empty-sig attempt:", ILedger(DIAMOND).activeLedgerRoot().charged);

        // ── Attempt 2: outsider submits with 64 bytes of garbage, 0 signers ───
        vm.startBroadcast(OUTSIDER_PK);
        try ISettle(DIAMOND).submitEpoch(block.timestamp + 1, bytes32(uint256(2)), new bytes(64), 0, 500e6, ded) {
            console.log(">>> ACCEPTED with 64 bytes of garbage signature");
        } catch Error(string memory reason) {
            console.log(">>> rejected (garbage 64B sig):", reason);
        } catch {
            console.log(">>> rejected (garbage 64B sig): no reason / revert");
        }
        vm.stopBroadcast();
        console.log("active root charged after garbage-sig attempt:", ILedger(DIAMOND).activeLedgerRoot().charged);
    }
}
