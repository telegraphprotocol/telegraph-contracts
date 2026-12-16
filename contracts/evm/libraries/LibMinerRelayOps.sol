// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./LibMetaTx.sol";
import "./LibMinerRegistryOps.sol";
import "./DiamondStorage.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title LibMinerRelayOps
/// @notice The relayed miner entry points (registerMinerFor, updateMinerFor,
/// deregisterMinerFor, and MinerLifecycleFacet's reregisterMinerFor): verify the miner's EIP-712 signature, consume its
/// nonce, then run the same registration path as a direct call
/// (LibMinerRegistryOps). A linked library run through delegatecall on the
/// diamond's storage; separate only so every piece deploys in one transaction
/// under EIP-7825. See LibMetaTx for why a signature and not a plain address.
library LibMinerRelayOps {
    /// EIP-712 type hashes. `supportedIntents` is hashed as the keccak of the
    /// concatenated per-item keccaks, per EIP-712's encoding of dynamic arrays
    /// of dynamic types -- so a relayer cannot add, drop or reorder an intent.
    bytes32 private constant REGISTER_MINER_TYPEHASH = keccak256(
        "RegisterMiner(address miner,string yamlUrl,bytes32 yamlHash,address feeAddress,uint256 minPriceUsdc,string[] supportedIntents,uint256 maxBond,uint256 nonce,uint256 deadline)"
    );
    bytes32 private constant DEREGISTER_MINER_TYPEHASH =
        keccak256("DeregisterMiner(address miner,uint256 registrationId,uint256 nonce,uint256 deadline)");
    bytes32 private constant UPDATE_MINER_TYPEHASH = keccak256(
        "UpdateMiner(address miner,uint256 oldRegistrationId,string yamlUrl,bytes32 yamlHash,address feeAddress,uint256 minPriceUsdc,string[] supportedIntents,uint256 maxBond,uint256 nonce,uint256 deadline)"
    );
    bytes32 private constant REREGISTER_MINER_TYPEHASH = keccak256(
        "ReregisterMiner(address miner,uint256 registrationId,string yamlUrl,bytes32 yamlHash,address feeAddress,uint256 minPriceUsdc,string[] supportedIntents,uint256 maxBond,uint256 nonce,uint256 deadline)"
    );

    /// @notice registerMinerFor: `miner` signed every argument; the bond is
    /// paid by `miner`, not the relayer, and is at most the signed `maxBond`.
    function registerFor(
        address miner,
        string calldata yamlUrl,
        bytes32 yamlHash,
        address feeAddress,
        uint256 minPriceUsdc,
        string[] calldata supportedIntents,
        uint256 maxBond,
        uint256 deadline,
        bytes calldata signature
    ) external returns (uint256 registrationId) {
        _authorizeRegister(miner, yamlUrl, yamlHash, feeAddress, minPriceUsdc, supportedIntents, maxBond, deadline, signature);
        uint256 before = bondTokenOf(miner);
        registrationId = LibMinerRegistryOps.registerNew(
            miner, yamlUrl, yamlHash, feeAddress, minPriceUsdc, supportedIntents, 0, miner
        );
        requireBondWithin(miner, before, maxBond);
    }

    /// @notice deregisterMinerFor: ownership is still enforced by the
    /// deregistration itself; the signature proves who is asking.
    function deregisterFor(address miner, uint256 registrationId, uint256 deadline, bytes calldata signature) external {
        LibMetaTx.authorize(
            miner,
            keccak256(abi.encode(DEREGISTER_MINER_TYPEHASH, miner, registrationId, LibMetaTx.nonceOf(miner), deadline)),
            deadline,
            signature
        );
        LibMinerRegistryOps.deregisterAndRelease(miner, registrationId);
    }

    /// @notice updateMinerFor: `miner` signed every argument; a bond increase
    /// is paid by `miner`, not the relayer, and is at most the signed
    /// `maxBond`. Ownership of the old registration is still enforced by the
    /// update itself.
    function updateFor(
        address miner,
        uint256 oldRegistrationId,
        string calldata yamlUrl,
        bytes32 yamlHash,
        address feeAddress,
        uint256 minPriceUsdc,
        string[] calldata supportedIntents,
        uint256 maxBond,
        uint256 deadline,
        bytes calldata signature
    ) external returns (uint256 newRegistrationId) {
        _authorizeOnId(
            UPDATE_MINER_TYPEHASH, miner, oldRegistrationId, yamlUrl, yamlHash, feeAddress, minPriceUsdc,
            supportedIntents, maxBond, deadline, signature
        );
        uint256 before = bondTokenOf(miner);
        newRegistrationId = LibMinerRegistryOps.update(
            miner, oldRegistrationId, yamlUrl, yamlHash, feeAddress, minPriceUsdc, supportedIntents
        );
        requireBondWithin(miner, before, maxBond);
    }

    /// @notice reregisterMinerFor: as updateFor, for an ended registration
    /// (ReregisterMiner); its bond is paid by `miner`, at most `maxBond`.
    function reregisterFor(
        address miner,
        uint256 registrationId,
        string calldata yamlUrl,
        bytes32 yamlHash,
        address feeAddress,
        uint256 minPriceUsdc,
        string[] calldata supportedIntents,
        uint256 maxBond,
        uint256 deadline,
        bytes calldata signature
    ) external {
        _authorizeOnId(
            REREGISTER_MINER_TYPEHASH, miner, registrationId, yamlUrl, yamlHash, feeAddress, minPriceUsdc,
            supportedIntents, maxBond, deadline, signature
        );
        uint256 before = bondTokenOf(miner);
        LibMinerRegistryOps.reregister(miner, registrationId, yamlUrl, yamlHash, feeAddress, minPriceUsdc, supportedIntents);
        requireBondWithin(miner, before, maxBond);
    }

    /// The USDC a relayed call takes from `payer` for its bond stays within what
    /// it signed (audit #17), so a relayer can't hold the signature until the bond
    /// parameters rise. A released bond waits in the diamond, so only a bond
    /// posting lowers the balance.
    function requireBondWithin(address payer, uint256 before, uint256 maxBond) internal view {
        uint256 left = bondTokenOf(payer);
        require(left >= before || before - left <= maxBond, "bond above maxBond");
    }

    function bondTokenOf(address a) internal view returns (uint256) {
        address t = DiamondStorage.getStorage().usdcToken;
        return t == address(0) ? 0 : IERC20(t).balanceOf(a);
    }

    function _hashIntents(string[] calldata supportedIntents) private pure returns (bytes32) {
        bytes32[] memory intentHashes = new bytes32[](supportedIntents.length);
        for (uint256 i = 0; i < supportedIntents.length; i++) {
            intentHashes[i] = keccak256(bytes(supportedIntents[i]));
        }
        return keccak256(abi.encodePacked(intentHashes));
    }

    /// UpdateMiner and ReregisterMiner: same fields, different type hash.
    function _authorizeOnId(
        bytes32 typehash,
        address miner,
        uint256 registrationId,
        string calldata yamlUrl,
        bytes32 yamlHash,
        address feeAddress,
        uint256 minPriceUsdc,
        string[] calldata supportedIntents,
        uint256 maxBond,
        uint256 deadline,
        bytes calldata signature
    ) private {
        LibMetaTx.authorize(
            miner,
            keccak256(
                abi.encode(
                    typehash,
                    miner,
                    registrationId,
                    keccak256(bytes(yamlUrl)),
                    yamlHash,
                    feeAddress,
                    minPriceUsdc,
                    _hashIntents(supportedIntents),
                    maxBond,
                    LibMetaTx.nonceOf(miner),
                    deadline
                )
            ),
            deadline,
            signature
        );
    }

    function _authorizeRegister(
        address miner,
        string calldata yamlUrl,
        bytes32 yamlHash,
        address feeAddress,
        uint256 minPriceUsdc,
        string[] calldata supportedIntents,
        uint256 maxBond,
        uint256 deadline,
        bytes calldata signature
    ) private {
        LibMetaTx.authorize(
            miner,
            keccak256(
                abi.encode(
                    REGISTER_MINER_TYPEHASH,
                    miner,
                    keccak256(bytes(yamlUrl)),
                    yamlHash,
                    feeAddress,
                    minPriceUsdc,
                    _hashIntents(supportedIntents),
                    maxBond,
                    LibMetaTx.nonceOf(miner),
                    deadline
                )
            ),
            deadline,
            signature
        );
    }
}
