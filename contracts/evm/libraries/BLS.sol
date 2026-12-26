// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import {Bytes} from "@openzeppelin/contracts/utils/Bytes.sol";

/// @title BLS
/// @notice WARNING: hand-written crypto (verification and hash-to-curve), not
/// externally audited; OpenZeppelin has no equivalent. Unused at launch (BLS
/// bypass on). Have it audited, or replace it with a maintained audited
/// library, before turning the bypass off.
/// @notice Real BLS12-381 signature verification and aggregation via the
/// EIP-2537 precompiles, a core Ethereum protocol precompile set, not a
/// chain-specific extension. Live on Ethereum mainnet since the
/// Prague/Electra (Pectra) hardfork, 2025-05-07; Base (an OP Stack L2)
/// mirrors the same precompiles via its own Isthmus hardfork, 2025-05-09.
/// This library has no dependency on which of the two it's deployed to.
/// Replaces a prior implementation whose "BLS" was a fake
/// hash-mod-a-BN254-prime construction with no real curve math, and which
/// separately had the base/scalar field constants swapped.
///
/// G1/G2 points and Fp elements are represented as raw `bytes` throughout,
/// matching the EIP-2537 precompiles' native wire format exactly, a
/// BLS12-381 Fp element is 381 bits and does NOT fit in a uint256/32-byte
/// word, so per-coordinate uint256 arrays (as an earlier draft of this
/// migration used) are not a valid representation here. Each Fp element is
/// a 64-byte slot (16 zero bytes + 48-byte big-endian value); a G1 point is
/// 128 bytes (x, y); a G2 point is 256 bytes (x.c0, x.c1, y.c0, y.c1).
library BLS {
    address internal constant G1ADD = address(0x0b);
    address internal constant G2ADD = address(0x0d);
    address internal constant PAIRING_CHECK = address(0x0f);
    address internal constant MAP_FP_TO_G1 = address(0x10);
    address internal constant MODEXP = address(0x05);

    uint256 internal constant FP_BYTES = 64;
    uint256 internal constant G1_BYTES = 128;
    uint256 internal constant G2_BYTES = 256;

    /// BLS12-381 base field prime, canonical 48-byte big-endian form (NOT
    /// EIP-2537-padded, this is the MODEXP precompile's modulus input,
    /// which wants the tight encoding, not the 64-byte padded one).
    bytes internal constant P_BYTES =
        hex"1a0111ea397fe69a4b1ba7b6434bacd764774b84f38512bf6730d2a0f6b0f6241eabfffeb153ffffb9feffffffffaaab";

    /// RFC 9380 domain separation tag for hash-to-curve. MUST match
    /// pkg/crypto/bls/signer.go's `dst` byte-for-byte, a mismatch here
    /// silently hashes to a different curve point and no signature will
    /// ever verify, with no error anywhere pointing at why.
    bytes internal constant DST = "TELEGRAPH_BLS_EPOCH_V1_";

    /// Separate domain for proof-of-possession signatures (registration),
    /// distinct from DST above. Without this, a PoP over
    /// keccak256(managerAddress) lives in the same message space as a real
    /// epoch/job signature, so a PoP could double as a signature over
    /// anything that happens to hash to the same 32 bytes. Must match
    /// pkg/crypto/bls/signer.go's `popDST` byte-for-byte.
    bytes internal constant POP_DST = "TELEGRAPH_BLS_POP_V1_";

    /// BLS12-381 G2 generator and its negation, EIP-2537 native encoding
    /// (256 bytes each: x.c0, x.c1, y.c0, y.c1). Cross-checked against
    /// gnark-crypto's own bls12381.Generators() output via a throwaway Go
    /// program, NOT the file's old constants, which (despite the
    /// surrounding comments) were actually BN254's G2 generator, verified
    /// mismatched against gnark's real BLS12-381 values before being
    /// replaced here.
    bytes internal constant G2_GENERATOR =
        hex"00000000000000000000000000000000024aa2b2f08f0a91260805272dc51051c6e47ad4fa403b02b4510b647ae3d1770bac0326a805bbefd48056c8c121bdb80000000000000000000000000000000013e02b6052719f607dacd3a088274f65596bd0d09920b61ab5da61bbdc7f5049334cf11213945d57e5ac7d055d042b7e000000000000000000000000000000000ce5d527727d6e118cc9cdc6da2e351aadfd9baa8cbdd3a76d429a695160d12c923ac9cc3baca289e193548608b82801000000000000000000000000000000000606c4a02ea734cc32acd2b02bc28b99cb3e287e85a763af267492ab572e99ab3f370d275cec1da1aaa9075ff05f79be";

    bytes internal constant G2_GENERATOR_NEGATED =
        hex"00000000000000000000000000000000024aa2b2f08f0a91260805272dc51051c6e47ad4fa403b02b4510b647ae3d1770bac0326a805bbefd48056c8c121bdb80000000000000000000000000000000013e02b6052719f607dacd3a088274f65596bd0d09920b61ab5da61bbdc7f5049334cf11213945d57e5ac7d055d042b7e000000000000000000000000000000000d1b3cc2c7027888be51d9ef691d77bcb679afda66c73f17f9ee3837a55024f78c71363275a75d75d86bab79f74782aa0000000000000000000000000000000013fa4d4a0ad8b1ce186ed5061789213d993923066dddaf1040bc3ff59f825c78df74f2d75467e25e0f55f8a00fa030ed";

    // ── Public API ──────────────────────────────────────────────────────

    /// Verify a single BLS signature: e(sig, G2_generator) == e(H(message), pubkey).
    /// signature is 128 bytes (G1), pubkey is 256 bytes (G2), both EIP-2537
    /// native encoding. Rejects the identity element for either input,
    /// otherwise e(0, -G2) * e(H(m), 0) = 1 for ANY message with neither a
    /// real key nor a real signature (bilinear pairing with the identity
    /// element is always 1) — this is the actual PoP-forgery bug, not a
    /// theoretical one; see registerValidatorProfile's callers.
    function verify(bytes memory signature, bytes32 message, bytes memory pubkey) internal view returns (bool) {
        require(signature.length == G1_BYTES, "BLS: bad signature length");
        require(pubkey.length == G2_BYTES, "BLS: bad pubkey length");
        require(!isIdentity(signature), "BLS: identity signature rejected");
        require(!isIdentity(pubkey), "BLS: identity pubkey rejected");
        bytes memory h = hashToG1(message, DST);
        return _pairingCheckTwo(signature, G2_GENERATOR_NEGATED, h, pubkey);
    }

    /// Verify a proof-of-possession signature under the dedicated PoP
    /// domain (see POP_DST) — same identity-rejection as verify(), plus
    /// domain separation so a PoP can never double as an epoch/job
    /// signature or vice versa.
    function verifyPoP(bytes memory signature, bytes32 message, bytes memory pubkey) internal view returns (bool) {
        require(signature.length == G1_BYTES, "BLS: bad signature length");
        require(pubkey.length == G2_BYTES, "BLS: bad pubkey length");
        require(!isIdentity(signature), "BLS: identity signature rejected");
        require(!isIdentity(pubkey), "BLS: identity pubkey rejected");
        bytes memory h = hashToG1(message, POP_DST);
        return _pairingCheckTwo(signature, G2_GENERATOR_NEGATED, h, pubkey);
    }

    /// True if every byte of `point` is zero — the EIP-2537 encoding of the
    /// identity element for both G1 (128 bytes) and G2 (256 bytes).
    function isIdentity(bytes memory point) internal pure returns (bool) {
        for (uint256 i = 0; i < point.length; i++) {
            if (point[i] != 0) return false;
        }
        return true;
    }

    /// Sum an arbitrary list of registered G2 pubkeys into one aggregate.
    /// Callers (SettlementFacet) pass exactly the bitmap-selected subset,
    /// this function has no opinion on which subset, it just sums what
    /// it's given. Rejects any individual identity pubkey rather than
    /// trusting that every caller only ever supplies pubkeys that already
    /// passed verifyPoP at registration — an identity entry would silently
    /// contribute nothing to the pairing check while still counting toward
    /// signerCount/tau() quorum (audit 2026-09-11).
    function aggregatePubkeys(bytes[] memory pubkeys) internal view returns (bytes memory) {
        require(pubkeys.length > 0, "BLS: empty pubkey set");
        require(!isIdentity(pubkeys[0]), "BLS: identity pubkey rejected");
        bytes memory agg = pubkeys[0];
        for (uint256 i = 1; i < pubkeys.length; i++) {
            require(!isIdentity(pubkeys[i]), "BLS: identity pubkey rejected");
            agg = _g2Add(agg, pubkeys[i]);
        }
        return agg;
    }

    /// Verify an aggregate signature against the sum of the given pubkeys,
    /// one pairing check, regardless of how many pubkeys were summed. If
    /// the caller's pubkey list doesn't match who actually contributed to
    /// aggSig, the aggregate signature and the aggregate pubkey won't
    /// correspond and this returns false.
    function verifyAggregate(bytes memory aggSig, bytes32 message, bytes[] memory pubkeys)
        internal
        view
        returns (bool)
    {
        require(aggSig.length == G1_BYTES, "BLS: bad signature length");
        require(!isIdentity(aggSig), "BLS: identity signature rejected");
        bytes memory aggPubkey = aggregatePubkeys(pubkeys);
        require(!isIdentity(aggPubkey), "BLS: identity aggregate pubkey");
        bytes memory h = hashToG1(message, DST);
        return _pairingCheckTwo(aggSig, G2_GENERATOR_NEGATED, h, aggPubkey);
    }

    // ── Hash to curve (RFC 9380, BLS12381G1_XMD:SHA-256_SSWU_RO_) ────────

    /// Maps a message to a G1 point via the standard RFC 9380 hash-to-curve
    /// suite: hash_to_field (count=2) -> MAP_FP_TO_G1 each (the precompile
    /// already includes the SSWU-to-isogenous-curve map and the isogeny
    /// back to G1, per the EIP-2537 spec) -> G1ADD the two -> clear cofactor.
    /// Must match gnark-crypto's HashToG1 exactly (see pkg/crypto/bls),
    /// this is the single most failure-prone piece of the whole migration;
    /// covered by shared test vectors against Go's real output, not just
    /// asserted correct by inspection.
    ///
    /// No separate cofactor-clearing step here: EIP-2537's MAP_FP_TO_G1
    /// precompile already includes cofactor clearing as part of the single
    /// mapping operation (unlike gnark-crypto's low-level MapToCurve1 +
    /// G1Isogeny, which compose the same result manually and require an
    /// explicit ClearCofactor call afterward). An earlier version of this
    /// function added a second clear-cofactor pass on top of the sum,
    /// which over-cleared an already-cleared point and produced a
    /// different (wrong) final value, caught by comparing this function's
    /// raw G1ADD output directly against gnark's real HashToG1 output for
    /// the same message: they matched exactly, before the extra step ran.
    function hashToG1(bytes32 message, bytes memory dst_) internal view returns (bytes memory) {
        bytes memory expanded = _expandMessageXmd(abi.encodePacked(message), 2 * FP_BYTES, dst_);
        bytes memory u0 = _reduceModP(Bytes.slice(expanded, 0, FP_BYTES));
        bytes memory u1 = _reduceModP(Bytes.slice(expanded, FP_BYTES, 2 * FP_BYTES));

        bytes memory q0 = _mapFpToG1(u0);
        bytes memory q1 = _mapFpToG1(u1);
        return _g1Add(q0, q1);
    }

    /// RFC 9380 §5.4.1 expand_message_xmd using SHA-256 (b_in_bytes=32,
    /// r_in_bytes=64, SHA-256's block size). Ported line-for-line from
    /// gnark-crypto's field/hash.ExpandMsgXmd (the function pkg/crypto/bls
    /// actually calls via fp.Hash), not derived independently from the RFC
    /// text, specifically so this matches Go's real behavior rather than a
    /// second, possibly-subtly-different reading of the spec.
    function _expandMessageXmd(bytes memory msg_, uint256 lenInBytes, bytes memory dst_)
        private
        pure
        returns (bytes memory)
    {
        uint256 ell = (lenInBytes + 31) / 32; // ceil(lenInBytes / 32)
        require(ell <= 255, "BLS: invalid lenInBytes");
        require(dst_.length <= 255, "BLS: invalid dst size");
        bytes memory dstPrime = abi.encodePacked(dst_, uint8(dst_.length));

        bytes memory zPad = new bytes(64); // r_in_bytes zero padding
        bytes memory libStr = abi.encodePacked(uint8(lenInBytes >> 8), uint8(lenInBytes), uint8(0));

        bytes32 b0 = sha256(abi.encodePacked(zPad, msg_, libStr, dstPrime));
        bytes32 b1 = sha256(abi.encodePacked(b0, uint8(1), dstPrime));

        bytes memory res = new bytes(lenInBytes);
        _copy(res, 0, abi.encodePacked(b1), lenInBytes < 32 ? lenInBytes : 32);

        bytes32 bPrev = b1;
        for (uint256 i = 2; i <= ell; i++) {
            bytes32 strxor = b0 ^ bPrev;
            bytes32 bi = sha256(abi.encodePacked(strxor, uint8(i), dstPrime));
            uint256 start = 32 * (i - 1);
            uint256 len = (start + 32 <= lenInBytes) ? 32 : (lenInBytes - start);
            _copy(res, start, abi.encodePacked(bi), len);
            bPrev = bi;
        }
        return res;
    }

    /// Reduces a raw 64-byte expand_message_xmd output block (a uniform
    /// 512-bit string, NOT yet EIP-2537-padded) mod the base field prime,
    /// via the MODEXP precompile (0x05) with exponent 1, arbitrary
    /// precision, since a 512-bit value doesn't fit in a uint256 to reduce
    /// with native arithmetic. Returns the result as a 64-byte EIP-2537 Fp
    /// slot, ready for MAP_FP_TO_G1.
    function _reduceModP(bytes memory chunk64) private view returns (bytes memory out64) {
        bytes memory input = abi.encodePacked(uint256(64), uint256(1), uint256(48), chunk64, uint8(1), P_BYTES);
        (bool ok, bytes memory result) = MODEXP.staticcall(input);
        require(ok && result.length == 48, "BLS: MODEXP reduce failed");
        out64 = new bytes(64);
        _copy(out64, 16, result, 48);
    }

    /// Copies up to `len` bytes of `src` into `dst` at `pos`, clamped to both
    /// (OpenZeppelin's Bytes.replace, which its v5.5.0 release lacks).
    function _copy(bytes memory dst, uint256 pos, bytes memory src, uint256 len) private pure {
        if (pos > dst.length) pos = dst.length;
        if (len > src.length) len = src.length;
        if (len > dst.length - pos) len = dst.length - pos;
        assembly ("memory-safe") {
            mcopy(add(add(dst, 0x20), pos), add(src, 0x20), len)
        }
    }

    // ── EIP-2537 precompile calls ──────────────────────────────────────

    function _mapFpToG1(bytes memory u64) private view returns (bytes memory) {
        (bool ok, bytes memory result) = MAP_FP_TO_G1.staticcall(u64);
        require(ok && result.length == G1_BYTES, "BLS: MAP_FP_TO_G1 failed");
        return result;
    }

    function _g1Add(bytes memory a, bytes memory b) private view returns (bytes memory) {
        (bool ok, bytes memory result) = G1ADD.staticcall(abi.encodePacked(a, b));
        require(ok && result.length == G1_BYTES, "BLS: G1ADD failed");
        return result;
    }

    function _g2Add(bytes memory a, bytes memory b) private view returns (bytes memory) {
        require(a.length == G2_BYTES && b.length == G2_BYTES, "BLS: bad G2 length");
        (bool ok, bytes memory result) = G2ADD.staticcall(abi.encodePacked(a, b));
        require(ok && result.length == G2_BYTES, "BLS: G2ADD failed");
        return result;
    }

    function _pairingCheckTwo(bytes memory p1G1, bytes memory p1G2, bytes memory p2G1, bytes memory p2G2)
        private
        view
        returns (bool)
    {
        bytes memory input = abi.encodePacked(p1G1, p1G2, p2G1, p2G2);
        (bool ok, bytes memory result) = PAIRING_CHECK.staticcall(input);
        require(ok && result.length == 32, "BLS: PAIRING_CHECK failed");
        return uint256(bytes32(result)) == 1;
    }
}
