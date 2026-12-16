// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../evm/facets/ERC20Facet.sol";
import "../evm/facets/AdminFacet.sol";
import "../evm/facets/CrossChainFacet.sol";
import "../evm/facets/GasFacet.sol";
import "../evm/facets/SignerFacet.sol";
import "../evm/facets/RewardFacet.sol";
import "../evm/facets/ViewFacet.sol";
import "../evm/facets/PricingFacet.sol";
import "../evm/facets/WalletFacet.sol";
import "../evm/facets/core/Diamond.sol";
import "../evm/facets/core/DiamondLoupeFacet.sol";
import "../evm/interfaces/diamond/IDiamondCut.sol";
import "../evm/interfaces/diamond/IDiamondLoupe.sol";

/**
 * @title DiamondTestHelper
 * @notice Shared helper contract for Diamond tests
 */
contract DiamondTestHelper {
    // Deployment parameters constants
    string constant START_CHAIN = "ETH";
    uint256 constant CHAIN_ID = 1;
    string constant TOKEN_NAME = "Telegraph";
    string constant TOKEN_SYMBOL = "MSG";
    address constant ENTRY_ADDRESS = address(0);
    uint256 constant ENTRY_FEE = 1 ether;

    /**
     * @notice Deploy all facet contracts
     */
    function deployAllFacets() public returns (
        DiamondLoupeFacet diamondLoupeFacet,
        ERC20Facet erc20Facet,
        AdminFacet adminFacet,
        CrossChainFacet crossChainFacet,
        GasFacet gasFacet,
        SignerFacet signerFacet,
        RewardFacet rewardFacet,
        ViewFacet viewFacet,
        PricingFacet pricingFacet,
        WalletFacet walletFacet
    ) {
        diamondLoupeFacet = new DiamondLoupeFacet();
        erc20Facet = new ERC20Facet();
        adminFacet = new AdminFacet();
        crossChainFacet = new CrossChainFacet();
        gasFacet = new GasFacet();
        signerFacet = new SignerFacet();
        rewardFacet = new RewardFacet();
        viewFacet = new ViewFacet();
        pricingFacet = new PricingFacet();
        walletFacet = new WalletFacet();
    }

    /**
     * @notice Get function selectors for DiamondLoupeFacet
     */
    function getDiamondLoupeSelectors() public pure returns (bytes4[] memory) {
        bytes4[] memory selectors = new bytes4[](4);
        selectors[0] = IDiamondLoupe.facets.selector;
        selectors[1] = IDiamondLoupe.facetFunctionSelectors.selector;
        selectors[2] = IDiamondLoupe.facetAddresses.selector;
        selectors[3] = IDiamondLoupe.facetAddress.selector;
        return selectors;
    }

    /**
     * @notice Get function selectors for ERC20Facet
     */
    function getERC20Selectors() public pure returns (bytes4[] memory) {
        bytes4[] memory selectors = new bytes4[](13);
        selectors[0] = ERC20Facet.name.selector;
        selectors[1] = ERC20Facet.symbol.selector;
        selectors[2] = ERC20Facet.decimals.selector;
        selectors[3] = ERC20Facet.totalSupply.selector;
        selectors[4] = ERC20Facet.balanceOf.selector;
        selectors[5] = ERC20Facet.transfer.selector;
        selectors[6] = ERC20Facet.allowance.selector;
        selectors[7] = ERC20Facet.approve.selector;
        selectors[8] = ERC20Facet.transferFrom.selector;
        selectors[9] = ERC20Facet.increaseAllowance.selector;
        selectors[10] = ERC20Facet.decreaseAllowance.selector;
        selectors[11] = ERC20Facet.initializeERC20.selector;
        // Note: IERC20 interface functions are included above
        return selectors;
    }

    /**
     * @notice Get function selectors for AdminFacet
     */
    function getAdminSelectors() public pure returns (bytes4[] memory) {
        bytes4[] memory selectors = new bytes4[](11);
        selectors[0] = AdminFacet.initializeDiamond.selector;
        selectors[1] = AdminFacet.diamondCut.selector;
        selectors[2] = AdminFacet.owner.selector;
        selectors[3] = AdminFacet.pendingOwner.selector;
        selectors[4] = AdminFacet.transferOwnership.selector;
        selectors[5] = AdminFacet.acceptOwnership.selector;
        selectors[6] = AdminFacet.setEntryFees.selector;
        selectors[7] = AdminFacet.setStartChain.selector;
        selectors[8] = AdminFacet.setChainType.selector;
        selectors[9] = AdminFacet.setDistributionContract.selector;
        selectors[10] = AdminFacet.setPriceMapping.selector;
        return selectors;
    }

    /**
     * @notice Get function selectors for CrossChainFacet
     */
    function getCrossChainSelectors() public pure returns (bytes4[] memory) {
        bytes4[] memory selectors = new bytes4[](2);
        selectors[0] = CrossChainFacet.outboundMessage.selector;
        selectors[1] = CrossChainFacet.executeInboundMessage.selector;
        return selectors;
    }

    /**
     * @notice Get function selectors for GasFacet
     */
    function getGasSelectors() public pure returns (bytes4[] memory) {
        bytes4[] memory selectors = new bytes4[](7);
        selectors[0] = GasFacet.depositGas.selector;
        selectors[1] = GasFacet.getUserGasBalance.selector;
        selectors[2] = GasFacet.setERC20Allowance.selector;
        selectors[3] = GasFacet.requestNativeWithdraw.selector;
        selectors[4] = GasFacet.executeNativeWithdraw.selector;
        selectors[5] = GasFacet.setWithdrawalManager.selector;
        selectors[6] = GasFacet.setNodeManager.selector;
        return selectors;
    }

    /**
     * @notice Get function selectors for SignerFacet
     */
    function getSignerSelectors() public pure returns (bytes4[] memory) {
        bytes4[] memory selectors = new bytes4[](6);
        selectors[0] = SignerFacet.superAdminAddSigner.selector;
        selectors[1] = SignerFacet.superAdminRemoveSigner.selector;
        selectors[2] = SignerFacet.superAdminEmptySigners.selector;
        selectors[3] = SignerFacet.addSigner.selector;
        selectors[4] = SignerFacet.removeSigner.selector;
        selectors[5] = SignerFacet.getSigners.selector;
        return selectors;
    }

    /**
     * @notice Get function selectors for RewardFacet
     */
    function getRewardSelectors() public pure returns (bytes4[] memory) {
        bytes4[] memory selectors = new bytes4[](5);
        selectors[0] = RewardFacet.claimReward.selector;
        selectors[1] = RewardFacet.getUnclaimedRewards.selector;
        selectors[2] = RewardFacet.updateTokenReward.selector;
        selectors[3] = RewardFacet.updateRewardsPerShare.selector;
        selectors[4] = RewardFacet.fundRewardPool.selector;
        return selectors;
    }

    /**
     * @notice Get function selectors for ViewFacet
     */
    function getViewSelectors() public pure returns (bytes4[] memory) {
        bytes4[] memory selectors = new bytes4[](12);
        selectors[0] = ViewFacet.getOutboundTransaction.selector;
        selectors[1] = ViewFacet.getInboundTransaction.selector;
        selectors[2] = ViewFacet.getSubnetRequest.selector;
        selectors[3] = ViewFacet.determineFeeInCoin.selector;
        selectors[4] = ViewFacet.validationRead.selector;
        selectors[5] = ViewFacet.outboundIndex.selector;
        selectors[6] = ViewFacet.chainId.selector;
        selectors[7] = ViewFacet.entryFees.selector;
        selectors[8] = ViewFacet.isMainnet.selector;
        selectors[9] = ViewFacet.distributionContract.selector;
        selectors[10] = ViewFacet.priceMapping.selector;
        selectors[11] = ViewFacet.isValidSigner.selector;
        return selectors;
    }

    function getPricingSelectors() public pure returns (bytes4[] memory) {
        bytes4[] memory selectors = new bytes4[](10);
        selectors[0] = PricingFacet.setDemandTiers.selector;
        selectors[1] = PricingFacet.getDemandMultiplier.selector;
        selectors[2] = PricingFacet.getSignalPrice.selector;
        selectors[3] = PricingFacet.getDemandTiers.selector;
        selectors[4] = PricingFacet.setIntentVolumes.selector;
        selectors[5] = PricingFacet.getIntentVolume.selector;
        selectors[6] = PricingFacet.setVolumeOracle.selector;
        selectors[7] = PricingFacet.volumeOracle.selector;
        selectors[8] = PricingFacet.getIntentMultiplier.selector;
        selectors[9] = PricingFacet.getIntentSignalPrice.selector;
        return selectors;
    }

    function getWalletSelectors() public pure returns (bytes4[] memory) {
        bytes4[] memory selectors = new bytes4[](6);
        selectors[0] = WalletFacet.gasReserveBalance.selector;
        selectors[1] = WalletFacet.fundGasSubsidyPool.selector;
        selectors[2] = WalletFacet.gasSubsidyPoolBalance.selector;
        selectors[3] = WalletFacet.reimburseFromSubsidy.selector;
        selectors[4] = WalletFacet.reimburseGas.selector;
        selectors[5] = WalletFacet.setGasUsdcRate.selector;
        return selectors;
    }

    /**
     * @notice Deploy Diamond with all facets
     */
    function deployDiamond(address owner) public returns (Diamond diamond) {
        (
            DiamondLoupeFacet diamondLoupeFacet,
            ERC20Facet erc20Facet,
            AdminFacet adminFacet,
            CrossChainFacet crossChainFacet,
                GasFacet gasFacet,
            SignerFacet signerFacet,
            RewardFacet rewardFacet,
            ViewFacet viewFacet,
            PricingFacet pricingFacet,
            WalletFacet walletFacet
        ) = deployAllFacets();

        // Build FacetCut array
        IDiamondCut.FacetCut[] memory allCuts = new IDiamondCut.FacetCut[](10);

        allCuts[0] = IDiamondCut.FacetCut({
            facetAddress: address(diamondLoupeFacet),
            action: IDiamondCut.FacetCutAction.Add,
            functionSelectors: getDiamondLoupeSelectors()
        });
        allCuts[1] = IDiamondCut.FacetCut({
            facetAddress: address(erc20Facet),
            action: IDiamondCut.FacetCutAction.Add,
            functionSelectors: getERC20Selectors()
        });
        allCuts[2] = IDiamondCut.FacetCut({
            facetAddress: address(adminFacet),
            action: IDiamondCut.FacetCutAction.Add,
            functionSelectors: getAdminSelectors()
        });
        allCuts[3] = IDiamondCut.FacetCut({
            facetAddress: address(crossChainFacet),
            action: IDiamondCut.FacetCutAction.Add,
            functionSelectors: getCrossChainSelectors()
        });
        allCuts[5] = IDiamondCut.FacetCut({
            facetAddress: address(gasFacet),
            action: IDiamondCut.FacetCutAction.Add,
            functionSelectors: getGasSelectors()
        });
        allCuts[6] = IDiamondCut.FacetCut({
            facetAddress: address(signerFacet),
            action: IDiamondCut.FacetCutAction.Add,
            functionSelectors: getSignerSelectors()
        });
        allCuts[7] = IDiamondCut.FacetCut({
            facetAddress: address(rewardFacet),
            action: IDiamondCut.FacetCutAction.Add,
            functionSelectors: getRewardSelectors()
        });
        allCuts[8] = IDiamondCut.FacetCut({
            facetAddress: address(viewFacet),
            action: IDiamondCut.FacetCutAction.Add,
            functionSelectors: getViewSelectors()
        });
        allCuts[9] = IDiamondCut.FacetCut({
            facetAddress: address(pricingFacet),
            action: IDiamondCut.FacetCutAction.Add,
            functionSelectors: getPricingSelectors()
        });
        allCuts[4] = IDiamondCut.FacetCut({
            facetAddress: address(walletFacet),
            action: IDiamondCut.FacetCutAction.Add,
            functionSelectors: getWalletSelectors()
        });

        // Deploy Diamond
        Diamond.DiamondArgs memory diamondArgs = Diamond.DiamondArgs({owner: owner});
        diamond = new Diamond(allCuts, diamondArgs);
    }

    /**
     * @notice Initialize Diamond with default parameters
     */
    /// The owner is the Diamond's (deployDiamond's `owner`); this sets the rest.
    function initializeDiamond(address diamond, address) public {
        bytes memory initData = abi.encodeWithSelector(
            AdminFacet.initializeDiamond.selector,
            START_CHAIN,
            CHAIN_ID,
            TOKEN_NAME,
            TOKEN_SYMBOL,
            ENTRY_ADDRESS,
            ENTRY_FEE
        );
        
        (bool success, bytes memory returnData) = diamond.call(initData);
        require(success, "Diamond initialization failed");
        if (returnData.length > 0) {
            // Check if there was an error
            assembly {
                if mload(returnData) {
                    let returndata_size := mload(returnData)
                    revert(add(32, returnData), returndata_size)
                }
            }
        }

        // Initialize ERC20 (only if not already initialized by initializeDiamond)
        // Note: initializeDiamond already sets _name and _symbol, so initializeERC20
        // will fail if called. We skip it here since initializeDiamond handles it.
        // If you need to call initializeERC20 separately, ensure _name is empty first.
    }

    /**
     * @notice Call function through Diamond
     */
    function callDiamondFunction(address diamond, bytes memory data) public returns (bool success, bytes memory returnData) {
        (success, returnData) = diamond.call(data);
    }

    /**
     * @notice Get facet address for function selector
     */
    function getFacetAddress(address diamond, bytes4 selector) public view returns (address) {
        IDiamondLoupe loupe = IDiamondLoupe(diamond);
        return loupe.facetAddress(selector);
    }

    /**
     * @notice Verify facet is registered
     */
    function verifyFacetRegistered(address diamond, address facetAddress) public view returns (bool) {
        IDiamondLoupe loupe = IDiamondLoupe(diamond);
        bytes4[] memory selectors = loupe.facetFunctionSelectors(facetAddress);
        return selectors.length > 0;
    }
}

