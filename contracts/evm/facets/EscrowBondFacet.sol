// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/DiamondStorage.sol";
import "../libraries/LibDiamond.sol";
import "../libraries/LibLedger.sol";
import "../libraries/LibLedgerProof.sol";
import "../libraries/LibMetaTx.sol";
import "../libraries/LibPause.sol";
import "../libraries/LibEscrowBond.sol";
import "./MinerRegistryFacet.sol";
import "./IntentRegistryFacet.sol";
import "./IntentCatalogFacet.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";

/// @title EscrowBondFacet
/// @notice Pay a registration bond from escrow, in the registration's own
/// transaction. It is a withdrawal whose destination is the bond: it raises
/// the owner's `withdrawn`, so the balance, challenge kind 2, the escrow
/// liability and the node's root builder already count it.
///
/// Two checks guard it. The contract: the amount fits the owner's balance
/// under the active root, less the highest charge of every live pending root
/// and any open request (the fallback withdrawal's maths), so no live root can
/// become overdrawn. The node (the attester): the amount also fits after
/// usage not rooted yet, which only the node knows; it holds the amount until
/// the payment lands or its deadline passes. setBondAttester(0) turns it off.
///
/// The USDC goes to the registrant, then the registration pulls its bond as
/// usual, so no bond path changes; the registrant must approve the diamond.
contract EscrowBondFacet {
    using SafeERC20 for IERC20;

    event EscrowBondPaid(
        address indexed owner, address indexed registrant, uint256 amount, uint256 nonce, bytes4 selector
    );
    event BondAttesterSet(address indexed attester);

    /// @notice Moves `p.amount` of `p.owner`'s escrow into the bond of the
    /// registration `call` (one of six: registerMiner, updateMiner,
    /// registerWasm, bondContributor, registerIntent, proposeIntent), run as
    /// the caller. `ownerSig` may be empty when the owner sends it.
    /// `proofs[0]` proves the owner in the active root (`activeSeq`), then one
    /// per non-vetoed pending root in sequence order (GET
    /// /v1/ledger/proof?mode=fallback; the node's attestation returns them).
    /// Returns the registration's return data.
    function payBondFromEscrow(
        LibEscrowBond.BondFromEscrow calldata p,
        bytes calldata ownerSig,
        bytes calldata attesterSig,
        uint64 activeSeq,
        LibLedger.LeafProof[][] calldata proofs,
        bytes calldata call
    ) external returns (bytes memory) {
        LibEscrowBond.enter();
        LibPause.whenNotPaused();
        address attester = LibEscrowBond.layout().attester;
        require(attester != address(0), "bond from escrow off");
        require(msg.sender == p.registrant, "bond: sender is not the registrant");
        require(block.timestamp <= p.deadline, "bond: expired");
        require(p.deadline <= block.timestamp + LibEscrowBond.MAX_TTL, "bond: deadline too far");
        require(call.length >= 4 && keccak256(call) == p.callHash, "bond: call does not match");
        bytes4 sel = bytes4(call[:4]);
        require(_allowed(sel), "bond: call not allowed");
        require(p.amount != 0 && p.amount <= type(uint64).max, "bond: bad amount");

        bytes32 payment = LibEscrowBond.paymentHash(p);
        if (p.owner != msg.sender) _checkOwner(p.owner, LibMetaTx.digest(payment), ownerSig);
        (address a, ECDSA.RecoverError e,) =
            ECDSA.tryRecoverCalldata(LibMetaTx.digest(LibEscrowBond.attestationHash(payment)), attesterSig);
        require(e == ECDSA.RecoverError.NoError && a == attester, "bond: bad attester signature");

        LibLedger.Layout storage l = LibLedger.layout();
        LibLedger.Account storage acct = l.accounts[p.owner];
        require(p.nonce == acct.bondNonce, "bond: nonce mismatch");
        require(p.amount <= _room(l, acct, p.owner, activeSeq, proofs), "bond: amount above the rooted escrow balance");

        acct.bondNonce += 1;
        acct.withdrawn += uint64(p.amount);
        l.totalWithdrawn += uint64(p.amount);
        emit EscrowBondPaid(p.owner, msg.sender, p.amount, p.nonce, sel);

        IERC20 usdc = IERC20(DiamondStorage.getStorage().usdcToken);
        uint256 before = usdc.balanceOf(msg.sender);
        usdc.safeTransfer(msg.sender, p.amount);
        address facet = LibDiamond.diamondStorage().selectorToFacetAndPosition[sel].facetAddress;
        require(facet != address(0), "bond: call not routed");
        (bool ok, bytes memory ret) = facet.delegatecall(call);
        if (!ok) {
            assembly ("memory-safe") {
                revert(add(ret, 32), mload(ret))
            }
        }
        require(usdc.balanceOf(msg.sender) <= before, "bond: the call did not take the whole amount");
        LibEscrowBond.exit();
        return ret;
    }

    /// @notice The node key that co-signs payments; 0 turns the feature off.
    function setBondAttester(address attester) external {
        LibDiamond.enforceIsContractOwner();
        LibEscrowBond.layout().attester = attester;
        emit BondAttesterSet(attester);
    }

    // ── Views ────────────────────────────────────────────────────────────────

    /// @notice The attester, and whether a payment can go through now.
    function bondFromEscrowConfig() external view returns (address attester, bool enabled) {
        attester = LibEscrowBond.layout().attester;
        enabled = attester != address(0) && !LibPause.layout().paused;
    }

    /// @notice The nonce `owner`'s next payment must carry.
    function bondNonce(address owner) external view returns (uint256) {
        return LibLedger.layout().accounts[owner].bondNonce;
    }

    /// @notice The EIP-712 digests the owner and the attester sign.
    function bondFromEscrowDigests(LibEscrowBond.BondFromEscrow calldata p)
        external
        view
        returns (bytes32 ownerDigest, bytes32 attesterDigest)
    {
        bytes32 payment = LibEscrowBond.paymentHash(p);
        return (LibMetaTx.digest(payment), LibMetaTx.digest(LibEscrowBond.attestationHash(payment)));
    }

    // ── Internals ────────────────────────────────────────────────────────────

    /// The relayed *For forms are out: they take the bond from the signer.
    function _allowed(bytes4 s) private pure returns (bool) {
        return s == MinerRegistryFacet.registerMiner.selector || s == MinerRegistryFacet.updateMiner.selector
            || s == IntentRegistryFacet.registerWasm.selector || s == IntentRegistryFacet.bondContributor.selector
            || s == IntentCatalogFacet.registerIntent.selector || s == IntentCatalogFacet.proposeIntent.selector;
    }

    /// ECDSA first (an EIP-7702 account has code but signs as an EOA), then EIP-1271.
    function _checkOwner(address owner, bytes32 digest, bytes calldata sig) private view {
        (address a, ECDSA.RecoverError e,) = ECDSA.tryRecoverCalldata(digest, sig);
        bool ok = e == ECDSA.RecoverError.NoError && a == owner;
        if (!ok && owner.code.length != 0) {
            ok = SignatureChecker.isValidERC1271SignatureNowCalldata(owner, digest, sig);
        }
        require(ok, "bond: bad owner signature");
    }

    /// The owner's balance under the active root, less the highest charge of
    /// every non-vetoed pending root and the open request, capped at what all
    /// depositors are owed. As executeWithdrawFallback.
    function _room(
        LibLedger.Layout storage l,
        LibLedger.Account storage acct,
        address owner,
        uint64 activeSeq,
        LibLedger.LeafProof[][] calldata proofs
    ) private view returns (uint256) {
        require(activeSeq == l.activeSeq, "ledger: stale proof, fetch a new one");
        require(proofs.length != 0, "ledger: proofs do not match the pending roots");
        (LibLedger.Root storage r,) = LibLedger.activeRoot();
        (uint64 chg, uint64 cred) = LibLedgerProof.resolve(r, owner, proofs[0]);
        // Every non-vetoed pending root is in the ring, so it is one of the last RING.
        uint256 latest = DiamondStorage.getStorage().stateSequence;
        uint256 s = latest >= activeSeq + LibLedger.RING ? latest - LibLedger.RING + 1 : activeSeq + 1;
        uint256 k = 1;
        for (; s <= latest; s++) {
            LibLedger.Root storage q = LibLedger.root(s);
            if (q.seq != s || LibLedger.isVetoed(q)) continue;
            require(k < proofs.length, "ledger: proofs do not match the pending roots");
            (uint64 c,) = LibLedgerProof.resolve(q, owner, proofs[k++]);
            if (c > chg) chg = c;
        }
        require(k == proofs.length, "ledger: proofs do not match the pending roots");
        uint256 plus = uint256(acct.deposited) + cred;
        uint256 minus = uint256(chg) + acct.withdrawn + acct.requested;
        uint256 room = plus > minus ? plus - minus : 0;
        uint256 e = LibLedger.escrowLiability();
        return room < e ? room : e;
    }
}
