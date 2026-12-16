// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/DiamondStorage.sol";
import "../libraries/LibDiamond.sol";
import "../libraries/LibDiamondCutOps.sol";
import "../libraries/LibAdminConfigOps.sol";
import "../libraries/LibParamsOps.sol";
import "../libraries/LibBounds.sol";
import "../interfaces/diamond/IDiamondCut.sol";

/**
 * @title AdminFacet
 * @notice Admin functions and the diamond's one owner (ERC-173, two-step transfer)
 * @dev This facet is upgradeable via diamondCut
 */
contract AdminFacet {
    using DiamondStorage for DiamondStorage.AppStorage;

    /// Emitted by LibDiamond during a cut (LibDiamondCutOps); declared here so
    /// it stays in this facet's ABI.
    event DiamondCut(IDiamondCut.FacetCut[] _diamondCut, address _init, bytes _calldata);
    /// The protocol parameters changed (LibParams).
    event ProtocolParamsSet(LibParams.Params params);
    /// Emitted by LibDiamond; declared here so they stay in this facet's ABI.
    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event ParamBoundsSet(
        uint256 maxDemandMultiplierBps, uint256 maxGasRefundPrice, uint256 maxJobBasePrice, uint256 minMinerBps
    );

    // The cut itself (LibDiamondCutOps) and the initializer and owner settings
    // (LibAdminConfigOps) run from linked libraries through delegatecall on this
    // diamond's storage, so the facet deploys in one transaction under
    // EIP-7825. Every owner check is LibDiamond.enforceIsContractOwner.

    /**
     * @notice Initialize Diamond (can only be called once). The owner is set by the Diamond constructor.
     * @param _startChain The start chain name
     * @param _chainId The chain ID
     * @param _name The ERC20 token name
     * @param _symbol The ERC20 token symbol
     * @param entryAddress The entry address (must be address(0))
     * @param entryFee The entry fee
     */
    function initializeDiamond(
        string memory _startChain,
        uint256 _chainId,
        string memory _name,
        string memory _symbol,
        address entryAddress,
        uint256 entryFee
    ) external {
        LibAdminConfigOps.initializeDiamond(_startChain, _chainId, _name, _symbol, entryAddress, entryFee);
    }

    /**
     * @notice Set entry fees for addresses
     * @param _address Array of addresses (must be address(0) for ETH entry fee)
     * @param _fee Array of fees corresponding to addresses
     */
    function setEntryFees(
        address[] memory _address,
        uint256[] memory _fee
    ) external {
        LibAdminConfigOps.setEntryFees(_address, _fee);
    }

    /**
     * @notice Set the start chain
     * @param _startChain The start chain name
     */
    function setStartChain(string memory _startChain) external {
        LibAdminConfigOps.setStartChain(_startChain);
    }

    /**
     * @notice Set chain type (mainnet or testnet)
     * @param _chain Chain name
     * @param _isMainnet Whether the chain is mainnet
     */
    function setChainType(
        string memory _chain,
        bool _isMainnet
    ) external {
        LibAdminConfigOps.setChainType(_chain, _isMainnet);
    }

    /**
     * @notice Set the distribution contract address
     * @param _contract Address of the distribution contract
     */
    function setDistributionContract(address _contract) external {
        LibAdminConfigOps.setDistributionContract(_contract);
    }

    /**
     * @notice Set price mapping between chains
     * @param startChain Starting chain name
     * @param endChain Ending chain name
     * @param price Price for the route
     */
    function setPriceMapping(
        string memory startChain,
        string memory endChain,
        uint256 price
    ) external {
        LibAdminConfigOps.setPriceMapping(startChain, endChain, price);
    }

    // ── Owner (ERC-173, two-step transfer as OZ Ownable2Step) ────────────────

    /// @notice The one account every admin function checks.
    function owner() external view returns (address) {
        return LibDiamond.contractOwner();
    }

    /// @notice The account that may accept ownership, or 0.
    function pendingOwner() external view returns (address) {
        return LibDiamond.pendingOwner();
    }

    /// @notice Owner only. Names the next owner, who takes over only when it
    /// calls acceptOwnership. 0 cancels; there is no renounce.
    function transferOwnership(address newOwner) external {
        LibDiamond.transferOwnership(newOwner);
    }

    /// @notice The pending owner takes over; the old owner loses every right.
    function acceptOwnership() external {
        LibDiamond.acceptOwnership();
    }

    /**
     * @notice Diamond cut function for upgrading facets (owner only)
     * @param _diamondCut Array of facet cuts
     * @param _init Address of initialization contract
     * @param _calldata Calldata for initialization
     */
    function diamondCut(
        IDiamondCut.FacetCut[] calldata _diamondCut,
        address _init,
        bytes calldata _calldata
    ) external {
        LibDiamond.enforceIsContractOwner();

        // LibDiamond.diamondCut, run from a linked library so this facet fits
        // in one transaction (EIP-7825). Authorization stays here, above.
        LibDiamondCutOps.cut(_diamondCut, _init, _calldata);
    }

    function setMachina(address _machina) external {
        LibAdminConfigOps.setMachina(_machina);
    }

    /// @notice Set the protocol parameters (withdrawal wait, job cancel delay
    /// and callback gas, validator unbonding and minimum stake, miner price
    /// floor, emission and Evaluator splits), each within its bounds
    /// (LibParams.check). Owner only.
    function setProtocolParams(LibParams.Params calldata p) external {
        LibParamsOps.setProtocolParams(p);
    }

    /// @notice The protocol parameters in force: the genesis values until
    /// setProtocolParams first runs.
    function protocolParams() external view returns (LibParams.Params memory) {
        return LibParams.get();
    }

    /// @notice The bounds setDemandTiers, setGasRefundMaxPrice, setJobBasePrice
    /// and setProtocolParams (miners' share) check against (LibBounds). Owner only;
    /// takes effect at the next set, a value already in force stays.
    function setParamBounds(
        uint256 maxDemandMultiplierBps,
        uint256 maxGasRefundPrice,
        uint256 maxJobBasePrice,
        uint256 minMinerBps
    ) external {
        LibDiamond.enforceIsContractOwner();
        LibBounds.set(maxDemandMultiplierBps, maxGasRefundPrice, maxJobBasePrice, minMinerBps);
    }

    /// @notice The bounds in force: the LibBounds defaults until setParamBounds runs.
    function paramBounds()
        external
        view
        returns (uint256 maxDemandMultiplierBps, uint256 maxGasRefundPrice, uint256 maxJobBasePrice, uint256 minMinerBps)
    {
        return LibBounds.get();
    }
}

