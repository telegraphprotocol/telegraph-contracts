// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "../evm/libraries/BLS.sol";

/// Directly satisfies the ticket's Forge acceptance criterion: "N synthetic
/// validator keys sign, aggregate, verifies on-chain with one pairing
/// check" and "removing a required signer's contribution causes verify to
/// fail/degrade", both provable here with zero dependency on the registry
/// or gossip. Fixtures are real BLS12-381 keys/signatures from
/// pkg/crypto/bls, not synthetic Solidity-side math.
contract BLSAggregateTest is Test {
    bytes internal constant MESSAGE_BYTES = "telegraph epoch 271 merkle root";
    bytes32 internal constant MESSAGE_HASH = keccak256(MESSAGE_BYTES);

    bytes internal constant PUBKEY_0 =
        hex"00000000000000000000000000000000014ed41dbbcf82baa8ef8561ff2802f3d6e42ac84488614d803cd9c79b3f1bf74b3059213bc419896e7b20c80524f2d8000000000000000000000000000000000e803ddb4b164b44153a064f3c8b873436bc9a3fc13d2340dad0db2b6e242702e2389730b931235f3e9e1c3fabfb791b000000000000000000000000000000000749c8467d10fe7d0760a6b351662ca37836536fe0f325264d19d1fbfd19cf3da0d36b5bfa4375914cff4da4d3c2830b00000000000000000000000000000000160da2056962ef9e902c583d191cc0adbd7777c1b2df5e5ec54f7f9b48404c5f9ba83c17600e8059e2a670a4f33915e7";
    bytes internal constant PUBKEY_1 =
        hex"000000000000000000000000000000000f5535901c3f99d7ec933226d3f65c523a3c53021a086c0666b995b72bbbf926d9d84d9b77dcc44a67d46e982fe318ea0000000000000000000000000000000007d72b207accd794f85a2fe5ea00979fc3226854dac4a40e25eb5081bf701cefe1b8fc48742a3b16350801e0e534d3ae000000000000000000000000000000000ee438942eabde372f8f21919e16086d2f37f195418af24bf17057037d8a32459e6b0b778cf3ab40946c8abfa9dfeb60000000000000000000000000000000000362f27fdb691b7834387a89e3b5e82173e41ce27d3d8db6c6587efea7abe1c83558df5d23f85a4008929235bdedbd5f";
    bytes internal constant PUBKEY_2 =
        hex"000000000000000000000000000000000c73285991169a36c371e1a61cdf5fb6d856e73d761d5b9a5bf76816981a2953ee057aeaf38fe189cd3a5b7b7f53a4ae00000000000000000000000000000000165573320560ef5f0b3729fb242fb27522a7d86d2bb25ad9aec3a1bf77460d4e259dde9d7a4bef82d66a5f8fdb7c1f41000000000000000000000000000000001069e58599475a1e158407ea0237004ada87f83f14529c38863bf099d553939e49bb36386f468df0bb1702f037fd08060000000000000000000000000000000005c114af83fe48211693392a709e2242679fe16fb37659c2a447ef0ae938e7d1f95e9f415fadb6833aa4534d213ea0c4";
    bytes internal constant PUBKEY_3 =
        hex"0000000000000000000000000000000019f8147bc0e00827ad46fe5d7b93ba10b824227d60305aa256bc8074c3bf595fbda0543e8a628bbde2334967482547c500000000000000000000000000000000181ad254e3d14ce6e127d21b23553e482c2148a4f33fe538f3f32800c474b3fcc05f78e2ac01b5ce8cae743a57b06bd5000000000000000000000000000000000bff51765ca3c59fe8c64b137f462255e3b22cd19ac5e68deaebf385cee2aa9e6c91acf02d37014d798e2c8100133f900000000000000000000000000000000010df39c44b248458cf355c7cbab6407340ca31575c7588d49352e0c6fd248b89e48f4ab269da2360f8838b17dfe4841f";
    bytes internal constant PUBKEY_4 =
        hex"0000000000000000000000000000000003f75abbfc9baf01883004371b8db8e1b428a6ce93844098f783bfc06f4efbc496bf8d6390c6817b719c5edd27347ec900000000000000000000000000000000026482f1cff7aca311c1bf227cfa3388c2a62d88df64cc1aabeea3afd6e0e0bacee1615fa80ff4b9ed9a6f189b928ff20000000000000000000000000000000002d2d8855a7eb74d97d5dc58275ed89509d7d603ecfb43b31df836b755ddbe83e1e65f7d18298e7cb55d296bce88ac3a00000000000000000000000000000000060b804ba56c64b19bf701abb2e25dd890ca51f310d8a94e699517bbaccda751381763871f5b211dda9ecf95f7d43ed1";

    // Aggregate of all 5 real signatures over MESSAGE_HASH.
    bytes internal constant AGG_ALL_5 =
        hex"0000000000000000000000000000000008dcdcddaa642ea1009b474b503b60fe3796ec89d2a9f93c31ea0ed8c8b9d263fb06c9e42fc994c4109504644241b2ed0000000000000000000000000000000008ba896a5b7c084df522894ef64325ddff51ad1c400e04533864fd314ffd7a27aba37e6f2b68cc98b561e87385f0fe61";
    // Aggregate of only 4 of 5 (signer #2's contribution dropped), but the
    // pubkey set below still claims all 5 contributed.
    bytes internal constant AGG_MISSING_ONE =
        hex"000000000000000000000000000000000c7cfb88fba22fa27a4f7a15eab7fcd88d6b929fd6c4b12c48ba45a45672ca3c0c0f0127818399aed188470619c7ea2f00000000000000000000000000000000044df74fae82003eefd82402b3a6969808a8d4896f9bf97b5a969ab75d8e0fe8adc337692e642e5de0a1db84ba53b5bf";

    function _allPubkeys() internal pure returns (bytes[] memory pubkeys) {
        pubkeys = new bytes[](5);
        pubkeys[0] = PUBKEY_0;
        pubkeys[1] = PUBKEY_1;
        pubkeys[2] = PUBKEY_2;
        pubkeys[3] = PUBKEY_3;
        pubkeys[4] = PUBKEY_4;
    }

    function test_AggregateOfAllFiveVerifies() public view {
        bool ok = BLS.verifyAggregate(AGG_ALL_5, MESSAGE_HASH, _allPubkeys());
        assertTrue(ok, "aggregate of all 5 real signatures failed to verify");
    }

    function test_DroppingOneSignerContributionFails() public view {
        // Same pubkey set (all 5 claimed as contributors), but the
        // aggregate signature only actually sums 4 of them, this is the
        // ticket's literal "removing a required signer's contribution
        // degrades verification" criterion. A mismatched aggregate/pubkey
        // pairing is exactly the kind of input that can make the pairing
        // precompile revert rather than return false (see BLS.t.sol's
        // tampered-signature test for the same reasoning), either outcome
        // (revert or false) is a correct rejection, so this accepts both.
        bool rejected;
        try this.verifyExternal(AGG_MISSING_ONE, MESSAGE_HASH, _allPubkeys()) returns (bool ok) {
            rejected = !ok;
        } catch {
            rejected = true;
        }
        assertTrue(rejected, "verification succeeded even though a required signer's contribution was missing");
    }

    function verifyExternal(bytes calldata aggSig, bytes32 message, bytes[] calldata pubkeys) external view returns (bool) {
        return BLS.verifyAggregate(aggSig, message, pubkeys);
    }
}
