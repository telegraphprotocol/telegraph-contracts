// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import "../evm/libraries/LibEntitlement.sol";

/// The node (pkg/flywheel) builds every entitlement root and Protocol_State_Root
/// the diamond checks, so the two implementations must agree bit for bit.
/// pkg/flywheel/testvectors/entitlement.json holds values computed by the Go
/// side; this suite recomputes each one with LibEntitlement and OpenZeppelin's
/// MerkleProof. Go's vectors_test.go checks the same file from the other side.
contract FlywheelVectorsTest is Test {
    string internal json;

    function setUp() public {
        json = vm.readFile("../pkg/flywheel/testvectors/entitlement.json");
    }

    function _u(string memory key) internal view returns (uint256) {
        return vm.parseUint(vm.parseJsonString(json, key));
    }

    function _h(string memory key) internal view returns (bytes32) {
        return vm.parseJsonBytes32(json, key);
    }

    function test_protocolStateRootMatchesGo() public view {
        for (uint256 i = 0; i < 2; i++) {
            string memory p = string.concat(".psr[", vm.toString(i), "]");
            LibEntitlement.Roots memory r = LibEntitlement.Roots({
                minerRoot: _h(string.concat(p, ".minerRoot")),
                minerTotal: _u(string.concat(p, ".minerTotal")),
                minerToTreasury: _u(string.concat(p, ".minerToTreasury")),
                evaluatorRoot: _h(string.concat(p, ".evaluatorRoot")),
                evaluatorTotal: _u(string.concat(p, ".evaluatorTotal")),
                evaluatorToTreasury: _u(string.concat(p, ".evaluatorToTreasury")),
                canonicalEvaluatorRoot: _h(string.concat(p, ".canonicalEvaluatorRoot")),
                blockDataRoot: _h(string.concat(p, ".blockDataRoot"))
            });
            assertEq(LibEntitlement.protocolStateRoot(r), _h(string.concat(p, ".expected")), "PSR");
        }
    }

    function test_minerLeavesMatchGo() public view {
        for (uint256 i = 0; i < 3; i++) {
            string memory p = string.concat(".minerLeaves[", vm.toString(i), "]");
            uint256 id = vm.parseJsonUint(json, string.concat(p, ".registrationId"));
            assertEq(LibEntitlement.minerLeaf(id, _u(string.concat(p, ".lifetime"))), _h(string.concat(p, ".expected")));
        }
    }

    function test_accountLeavesMatchGo() public view {
        for (uint256 i = 0; i < 2; i++) {
            string memory p = string.concat(".accountLeaves[", vm.toString(i), "]");
            address a = vm.parseJsonAddress(json, string.concat(p, ".account"));
            assertEq(LibEntitlement.accountLeaf(a, _u(string.concat(p, ".lifetime"))), _h(string.concat(p, ".expected")));
        }
    }

    /// Every proof the Go tree builder emits verifies under OpenZeppelin.
    function test_goMinerTreeProofsVerify() public view {
        bytes32 root = _h(".minerTree.root");
        for (uint256 i = 0; i < 3; i++) {
            string memory idx = vm.toString(i);
            uint256 id = vm.parseJsonUint(json, string.concat(".minerTree.registrationIds[", idx, "]"));
            uint256 lifetime = vm.parseUint(vm.parseJsonString(json, string.concat(".minerTree.lifetimes[", idx, "]")));
            bytes32[] memory proof = vm.parseJsonBytes32Array(json, string.concat(".minerTree.proofs[", idx, "]"));
            assertTrue(MerkleProof.verify(proof, root, LibEntitlement.minerLeaf(id, lifetime)), "Go proof rejected");
        }
    }
}
