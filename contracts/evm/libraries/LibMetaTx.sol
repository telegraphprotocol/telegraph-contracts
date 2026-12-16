// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

/**
 * @title LibMetaTx
 * @notice EIP-712 authorization so a principal can be someone other than
 *         `msg.sender`, without ever letting a caller claim to be someone they
 *         are not.
 *
 * Why this exists
 * ---------------
 * Every registration on this diamond used to bind its identity to `msg.sender`:
 * the miner IS whoever sent the transaction. That is simple and safe, but it
 * forces one wallet to do two unrelated jobs — prove who you are, and hold ETH
 * for gas — and it means the key that signs a registration is necessarily a hot
 * key with a funded balance.
 *
 * The `*For` entry points let those two jobs split: the principal signs, and
 * anyone at all can relay the transaction and pay the gas. A cold wallet can own
 * a registration it never sent a transaction from.
 *
 * Why a signature, and not just an address argument
 * -------------------------------------------------
 * The obvious version of "remove msg.sender" is to take the principal as a plain
 * parameter. That is a squatting vulnerability, not a feature: registration is
 * first-come-first-served and permissionless, so anyone could burn any address's
 * registration slot, or register junk YAML under a competitor's identity and
 * have it served as theirs. The signature is what makes the flexible version
 * safe — it proves the principal actually asked for this exact call.
 *
 * What the signature commits to
 * -----------------------------
 * Everything that could otherwise be swapped by a hostile relayer. Each facet
 * builds a struct hash over its own arguments, and this library binds it to:
 *
 *   - the EIP-712 domain (this chain, this diamond) — a signature cannot be
 *     replayed onto another deployment or another network;
 *   - the principal's own nonce — a relayer cannot submit the same signed call
 *     twice;
 *   - a deadline — a signature that is never relayed does not stay live forever.
 *
 * The relayer is deliberately NOT committed to. Anyone may relay; that is the
 * point, and it costs the principal nothing, because the relayer cannot alter a
 * single field the signature covers.
 */
library LibMetaTx {
    using DiamondStorage for DiamondStorage.AppStorage;

    /// EIP-712 domain. Version is bumped only if the struct encodings change in
    /// a way that would make an old signature mean something new.
    bytes32 private constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 private constant DOMAIN_NAME = keccak256("Telegraph");
    bytes32 private constant DOMAIN_VERSION = keccak256("1");

    /**
     * @notice The EIP-712 domain separator for this diamond on this chain.
     *
     * @dev Computed on every call rather than cached at init. A diamond's
     *      storage outlives any single facet, and a cached separator written by
     *      an older facet would silently keep signing for the wrong chainId
     *      after a fork. Recomputing is a few hashes and cannot go stale.
     *
     *      `address(this)` is the diamond, not the facet, because every call
     *      arrives through the diamond's fallback via delegatecall. That is what
     *      makes a signature valid for the diamond a user actually interacts
     *      with, rather than for a facet address they never see.
     */
    function domainSeparator() internal view returns (bytes32) {
        return keccak256(abi.encode(DOMAIN_TYPEHASH, DOMAIN_NAME, DOMAIN_VERSION, block.chainid, address(this)));
    }

    /// @notice The full EIP-712 digest for a facet's struct hash.
    function digest(bytes32 structHash) internal view returns (bytes32) {
        return MessageHashUtils.toTypedDataHash(domainSeparator(), structHash);
    }

    /**
     * @notice The next signature nonce for `principal`.
     * @dev Read this, include it in the struct hash, sign. It increments only on
     *      a successful `authorize`, so a reverted relay does not strip the
     *      principal of a nonce they would then have to re-read.
     */
    function nonceOf(address principal) internal view returns (uint256) {
        return DiamondStorage.getStorage().sigNonces[principal];
    }

    /**
     * @notice Verify that `principal` authorized this exact call, and consume
     *         their nonce.
     *
     * @param principal  Who the call acts as. Must be the recovered signer.
     * @param structHash The facet's EIP-712 struct hash, which MUST already
     *                   include the nonce returned by `nonceOf(principal)` and
     *                   the same `deadline` passed here.
     * @param deadline   Unix seconds after which the signature is dead.
     * @param signature  65-byte EIP-712 signature from `principal`.
     *
     * @dev Reverts on anything short of a perfect match. Recovery is done with
     *      OpenZeppelin's ECDSA rather than a bare `ecrecover`: a bare one
     *      returns address(0) for a malformed signature instead of reverting,
     *      and accepts the malleable high-`s` twin of every signature — which
     *      would let a relayer mint a second distinct-looking signature for a
     *      call the principal signed once.
     */
    function authorize(address principal, bytes32 structHash, uint256 deadline, bytes memory signature) internal {
        require(principal != address(0), "LibMetaTx: zero principal");
        require(block.timestamp <= deadline, "LibMetaTx: signature expired");

        address signer = ECDSA.recover(digest(structHash), signature);
        require(signer == principal, "LibMetaTx: bad signature");

        // Consumed only once everything above passed, so a failed relay leaves
        // the principal's nonce where they expect it.
        DiamondStorage.getStorage().sigNonces[principal]++;
    }
}
