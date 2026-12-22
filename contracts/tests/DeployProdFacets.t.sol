// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "../script/DeployProd.s.sol";
import "../script/DeployLocal.s.sol";
import "../evm/facets/ERC20Facet.sol";
import "../evm/facets/CrossChainFacet.sol";
import "../evm/facets/GasFacet.sol";
import "../evm/facets/SignerFacet.sol";
import "../evm/facets/RewardFacet.sol";

contract DeployProdHarness is DeployProd {
    function cuts() external returns (IDiamondCut.FacetCut[] memory) {
        return _deployFacetsAndBuildCuts();
    }

    function deployAndInit(address admin) external returns (address) {
        bytes memory init = abi.encodeWithSelector(
            AdminFacet.initializeDiamond.selector, "Ethereum", 1, "Telegraph", "MSG", address(0), 0
        );
        return _deployDiamond(_deployFacetsAndBuildCuts(), admin, init);
    }

    function ledgerSafety(bool testChain, address guardian, uint256 spacing) external pure {
        _requireLedgerSafety(testChain, guardian, spacing);
    }
}

contract DeployLocalHarness is DeployLocal {
    function cuts() external returns (IDiamondCut.FacetCut[] memory) {
        return _deployFacetsAndBuildCuts();
    }
}

/// Audit F-04: what the mainnet deploy installs. The legacy bridge, signer,
/// gas, reward and diamond-as-ERC20 facets are out of launch scope and each
/// carried a live hole (an open first-signer seat, a gas refund that spent
/// escrow twice, a one-way gas reserve), so none of their functions may be
/// routed. The functions the node, the startup guard and the scripts read
/// must still be.
contract DeployProdFacetsTest is Test {
    function _routed(IDiamondCut.FacetCut[] memory c, bytes4 sel) internal pure returns (bool) {
        for (uint256 i = 0; i < c.length; i++) {
            for (uint256 j = 0; j < c[i].functionSelectors.length; j++) {
                if (c[i].functionSelectors[j] == sel) return true;
            }
        }
        return false;
    }

    /// The mainnet deploy creates and initializes the diamond in one
    /// transaction, with the deployer as owner from that transaction. Once
    /// done, initialization is closed.
    function test_mainnetDeployInitializesInTheSameTransaction() public {
        address admin = address(0xAD31);
        address diamond = new DeployProdHarness().deployAndInit(admin);
        assertEq(AdminFacet(diamond).owner(), admin, "the owner is set at creation");
        assertEq(AdminFacet(diamond).pendingOwner(), address(0));

        vm.prank(address(0xBAD));
        vm.expectRevert("Contract is already initialized");
        AdminFacet(diamond).initializeDiamond("x", 1, "x", "x", address(0), 0);
    }

    /// No AuthLib entry point survives, nor a renounce, on either deploy; the
    /// four ERC-173 functions are AdminFacet's, beside diamondCut.
    function test_onlyTheErc173OwnerFunctionsAreRouted() public {
        address diamond = new DeployProdHarness().deployAndInit(address(0xAD31));
        IDiamondCut.FacetCut[] memory local = new DeployLocalHarness().cuts();
        string[8] memory gone = [
            "authorize(string)",
            "revokeAuth(string)",
            "getSuperAdmins()",
            "isOwner()",
            "initializeAuthLib(address[])",
            "superAdminVoteNewSuperAdmin(address)",
            "superAdminRemoveSuperAdmin(address)",
            "renounceOwnership()"
        ];
        for (uint256 i = 0; i < gone.length; i++) {
            bytes4 sel = bytes4(keccak256(bytes(gone[i])));
            assertEq(IDiamondLoupe(diamond).facetAddress(sel), address(0), gone[i]);
            assertFalse(_routed(local, sel), string.concat("DeployLocal: ", gone[i]));
        }
        address admin = IDiamondLoupe(diamond).facetAddress(IDiamondCut.diamondCut.selector);
        assertTrue(admin != address(0));
        bytes4[4] memory erc173 = [
            AdminFacet.owner.selector,
            AdminFacet.pendingOwner.selector,
            AdminFacet.transferOwnership.selector,
            AdminFacet.acceptOwnership.selector
        ];
        for (uint256 i = 0; i < erc173.length; i++) {
            assertEq(IDiamondLoupe(diamond).facetAddress(erc173[i]), admin, "an ERC-173 function off AdminFacet");
            assertTrue(_routed(local, erc173[i]), "DeployLocal: an ERC-173 function not routed");
        }
        assertTrue(ViewFacet(diamond).supportsInterface(0x7f5828d0), "ERC-173");
        assertTrue(ViewFacet(diamond).supportsInterface(0x01ffc9a7), "ERC-165");
    }

    function test_mainnetDeployRoutesNoLegacyFunction() public {
        IDiamondCut.FacetCut[] memory c = new DeployProdHarness().cuts();
        string[17] memory legacy = [
            "superAdminAddSigner(address,string,string)",
            "addSigner(address,string,string,bytes[],uint256[])",
            "getSigners()",
            "outboundMessage(uint256,bytes,address,uint256)",
            "executeInboundMessage(uint256,uint256,bytes,address,address,bytes[],uint256,uint256)",
            "outboundSubnetMessage(uint256,bytes,uint256)",
            "depositGas(uint256)",
            "setNodeManager(address,address)",
            "claimReward()",
            "fundRewardPool(uint256)",
            "transfer(address,uint256)",
            "initializeERC20(string,string,uint8)",
            "recordDelivery(address,uint256,bytes32)",
            "fundGasReserve(uint256)",
            "reimburseGas(address,address,uint256)",
            "setGasUsdcRate(uint256)",
            "transferFrom(address,address,uint256)"
        ];
        for (uint256 i = 0; i < legacy.length; i++) {
            assertFalse(_routed(c, bytes4(keccak256(bytes(legacy[i])))), legacy[i]);
        }
        // By selector, in case a legacy signature above is misspelled.
        assertFalse(_routed(c, SignerFacet.addSigner.selector), "SignerFacet.addSigner");
        assertFalse(_routed(c, CrossChainFacet.executeInboundMessage.selector), "CrossChain");
        assertFalse(_routed(c, GasFacet.depositGas.selector), "GasFacet");
        assertFalse(_routed(c, RewardFacet.claimReward.selector), "RewardFacet");
        assertFalse(_routed(c, ERC20Facet.initializeERC20.selector), "ERC20Facet");
        assertFalse(_routed(c, WalletFacet.reimburseGas.selector), "reimburseGas");

        // Still needed: the node (isBlacklisted, gasReserveBalance), the startup
        // guard and scripts (owner, usdcToken, machinaToken), the gas pool, the pause.
        assertTrue(_routed(c, WebSocketFacet.isBlacklisted.selector), "isBlacklisted");
        assertTrue(_routed(c, WebSocketFacet.unblacklistWallet.selector), "unblacklistWallet");
        assertTrue(_routed(c, WalletFacet.gasReserveBalance.selector), "gasReserveBalance");
        assertTrue(_routed(c, WalletFacet.fundGasSubsidyPool.selector), "fundGasSubsidyPool");
        assertTrue(_routed(c, AdminFacet.owner.selector), "owner");
        assertTrue(_routed(c, ViewFacet.usdcToken.selector), "usdcToken");
        assertTrue(_routed(c, ViewFacet.machinaToken.selector), "machinaToken");
        assertTrue(_routed(c, SettlementFacet.pause.selector), "pause");
        assertTrue(_routed(c, SettlementFacet.unpause.selector), "unpause");
        assertTrue(_routed(c, SettlementFacet.submitEpoch.selector), "submitEpoch");
        // The ledger: what the node probes at startup and what users call.
        assertTrue(_routed(c, LedgerFacet.activeLedgerRoot.selector), "activeLedgerRoot");
        assertTrue(_routed(c, LedgerFacet.executeWithdraw.selector), "executeWithdraw");
        assertTrue(_routed(c, LedgerFacet.activateLedger.selector), "activateLedger");
        assertTrue(_routed(c, LedgerFacet.setLedgerChargeCap.selector), "setLedgerChargeCap");
        bytes4[] memory ch = FacetSelectors.getLedgerChallengeSelectors();
        for (uint256 i = 0; i < ch.length; i++) {
            assertTrue(_routed(c, ch[i]), "a challenge");
        }
        bytes4[] memory eb = FacetSelectors.getEscrowBondSelectors();
        for (uint256 i = 0; i < eb.length; i++) {
            assertTrue(_routed(c, eb[i]), "a bond-from-escrow selector");
        }
    }

    /// A live chain needs the guardian and a least block spacing (review 11-16 M2).
    function test_liveDeployNeedsGuardianAndSpacing() public {
        DeployProdHarness h = new DeployProdHarness();
        vm.expectRevert(bytes("live chain: set LEDGER_GUARDIAN to the watcher's key"));
        h.ledgerSafety(false, address(0), 4 hours);
        vm.expectRevert(bytes("live chain: BLOCK_MIN_SPACING_SECONDS must not be 0"));
        h.ledgerSafety(false, address(0x6A4D), 0);
        h.ledgerSafety(false, address(0x6A4D), 1);
        h.ledgerSafety(true, address(0), 0); // test chains may skip both
    }

    /// The pre-ledger escrow and settlement paths are gone from both deploys.
    function test_noPreLedgerEscrowPathIsRouted() public {
        IDiamondCut.FacetCut[] memory prod = new DeployProdHarness().cuts();
        IDiamondCut.FacetCut[] memory local = new DeployLocalHarness().cuts();
        string[14] memory gone = [
            "submitEpoch(uint256,bytes32,bytes,uint256,uint256,(address,uint256)[])",
            "submitEpochChunked(uint256,bytes32,bytes,uint256,uint256,bytes32[],(address,uint256)[])",
            "applyEpochChunk(uint256,uint256,bytes32[],(address,uint256)[])",
            "closePendingEpochChunks()",
            "pendingEpochChunks()",
            "refundX402(uint256,(address,uint256)[])",
            "lastX402RefundBatch()",
            "effectiveBalance(address)",
            "escrowBalance(address)",
            "agentDebt(address)",
            "forgiveDebt(address,uint256)",
            "totalEscrowed()",
            "withdrawalUnlock(address)",
            "executeWithdraw()"
        ];
        for (uint256 i = 0; i < gone.length; i++) {
            bytes4 sel = bytes4(keccak256(bytes(gone[i])));
            assertFalse(_routed(prod, sel), gone[i]);
            assertFalse(_routed(local, sel), string.concat("DeployLocal: ", gone[i]));
        }
        assertEq(SettlementFacet.submitEpoch.selector, bytes4(0x999b8074), "submitEpoch carries the ledger header");
    }
}
