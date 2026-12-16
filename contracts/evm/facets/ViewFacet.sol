// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/DiamondStorage.sol";
import "../libraries/LibDiamond.sol";
import "../interfaces/OnChainData.sol";

/**
 * @title ViewFacet
 * @notice View/getter functions for PortContract
 * @dev This facet is upgradeable via diamondCut
 */
contract ViewFacet {
    using DiamondStorage for DiamondStorage.AppStorage;

    // ── ERC-165 introspection (audit 2026-07-30, M-01) ───────────────────────
    //
    // The Diamond constructor sets supportedInterfaces[IERC165 | IDiamondCut |
    // IDiamondLoupe | IERC173] = true; supportsInterface serves those flags.
    // The ERC-173 owner functions are on AdminFacet.

    /// @notice ERC-165 interface detection.
    function supportsInterface(bytes4 interfaceId) external view returns (bool) {
        return LibDiamond.diamondStorage().supportedInterfaces[interfaceId];
    }

    /**
     * @notice Get outbound transaction details
     * @param index The transaction index
     * @return sender The sender address
     * @return feeAmount The fee amount
     * @return destination The destination address
     * @return chain The destination chain
     * @return preferredNode The preferred node
     * @return OPCode The operation code
     */
    function getOutboundTransaction(uint256 index)
        external
        view
        returns (
            address sender,
            uint256 feeAmount,
            address destination,
            string memory chain,
            string memory preferredNode,
            string memory OPCode
        )
    {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        DiamondStorage.OutboundTransactions storage outboundTx = ds.outboundHistory[index];
        return (
            outboundTx.sender,
            outboundTx.feeAmount,
            outboundTx.destination,
            outboundTx.chain,
            outboundTx.preferredNode,
            outboundTx.OPCode
        );
    }

    /**
     * @notice Get ERC20 allowance for user and token
     * @param user The user address
     * @param token The token address
     * @return The allowance amount
     */
    function getERC20Allowance(address user, address token) external view returns (uint256) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        return ds.erc20Allowances[user][token];
    }

    /**
     * @notice Get inbound transaction details
     * @param index The transaction index
     * @return amount The amount
     * @return sender The sender address
     * @return destination The destination address
     * @return chain The source chain
     */
    function getInboundTransaction(uint256 index)
        external
        view
        returns (uint256 amount, address sender, address destination, string memory chain)
    {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        DiamondStorage.InboundTransactions storage inboundTx = ds.inboundHistory[index];
        return (inboundTx.amount, inboundTx.sender, inboundTx.destination, inboundTx.chain);
    }

    /**
     * @notice Get subnet request details
     * @param id The request ID
     * @return sender The sender address
     * @return subnetId The subnet ID
     * @return endpoint The endpoint
     * @return callbackContract The callback contract address
     * @return timestamp The timestamp
     * @return processed Whether the request is processed
     */
    function getSubnetRequest(uint256 id)
        external
        view
        returns (
            address sender,
            uint256 subnetId,
            string memory endpoint,
            address callbackContract,
            uint256 timestamp,
            bool processed
        )
    {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        DiamondStorage.SubnetRequest storage request = ds.subnetRequests[id];
        return (
            request.sender,
            request.subnetId,
            request.endpoint,
            request.callbackContract,
            request.timestamp,
            request.processed
        );
    }

    /**
     * @notice Determine fee in coin for a route
     * @param endChain The destination chain
     * @return The fee amount
     */
    function determineFeeInCoin(string memory endChain) external view returns (uint256) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        return ds.priceMapping[ds.startChain][endChain];
    }

    /**
     * @notice Validate if executeInboundMessage will succeed
     * @param _startChain The source chain name
     * @param sender The message sender address
     * @param destination The destination contract address
     * @param data The message data
     * @param tokenAddress The token address
     * @return success Whether execution will succeed
     * @return reason Error reason if execution will fail
     * @return estimatedGasCost Estimated gas cost
     */
    function validationRead(
        string memory _startChain,
        address sender,
        address destination,
        OnChainData memory data,
        address tokenAddress
    ) external view returns (bool success, string memory reason, uint256 estimatedGasCost) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();

        // Check if user has sufficient native balance for gas reimbursement
        uint256 userBalance = ds.userGasBalances[sender];

        // Estimate gas cost (simplified - actual implementation may vary)
        uint256 estimatedGas = 100000; // Base estimate
        uint256 estimatedCost = estimatedGas * tx.gasprice;

        // Check if user has sufficient balance for gas cost
        if (userBalance < estimatedCost) {
            return (false, "Insufficient balance: need gas cost for reimbursement", estimatedCost);
        }

        // Check chain compatibility
        bool currentChainIsMainnet = ds.isMainnet[ds.startChain];
        bool senderChainIsMainnet = ds.isMainnet[_startChain];
        if (currentChainIsMainnet != senderChainIsMainnet) {
            return (false, "Cannot accept messages between mainnet and testnet", estimatedCost);
        }

        // All validations passed
        return (true, "", estimatedCost);
    }

    /**
     * @notice Get the current outbound index
     * @return The current outbound index
     */
    function outboundIndex() external view returns (uint256) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        return ds.outboundIndex;
    }

    /// @notice The chain this diamond runs on (audit #17: the stored copy
    /// could be set to anything and protected nothing).
    function chainId() external view returns (uint256) {
        return block.chainid;
    }

    /**
     * @notice Get entry fee for an address
     * @param feeAddress The fee address
     * @return The entry fee
     */
    function entryFees(address feeAddress) external view returns (uint256) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        return ds.entryFees[feeAddress];
    }

    /**
     * @notice Check if a chain is mainnet
     * @param chain The chain name
     * @return Whether the chain is mainnet
     */
    function isMainnet(string memory chain) external view returns (bool) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        return ds.isMainnet[chain];
    }

    /**
     * @notice Get the distribution contract address
     * @return The distribution contract address
     */
    function distributionContract() external view returns (address) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        return ds.distributionContract;
    }

    /**
     * @notice Get price mapping between two chains
     * @param startChain The start chain
     * @param endChain The end chain
     * @return The price
     */
    function priceMapping(string memory startChain, string memory endChain) external view returns (uint256) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        return ds.priceMapping[startChain][endChain];
    }

    /**
     * @notice Check if a signer is valid
     * @param signer The signer address
     * @return Whether the signer is valid
     */
    function isValidSigner(address signer) external view returns (bool) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        return ds.isValidSigner[signer];
    }

    /**
     * @notice Get the USDC token address
     * @return The USDC token address
     */
    function usdcToken() external view returns (address) {
        return DiamondStorage.getStorage().usdcToken;
    }

    function machinaToken() external view returns (address) {
        return DiamondStorage.getStorage().machinaToken;
    }

    function swapRouter() external view returns (address) {
        return DiamondStorage.getStorage().swapRouter;
    }

    function swapSlippageBPS() external view returns (uint256) {
        return DiamondStorage.getStorage().swapSlippageBPS;
    }

    function jobBasePrice() external view returns (uint256) {
        return DiamondStorage.getStorage().jobBasePrice;
    }

    function jobCount() external view returns (uint256) {
        return DiamondStorage.getStorage().jobCounter;
    }

    /**
     * @notice Get signer details
     * @param signerAddress The signer address
     * @return domain The signer domain
     * @return moniker The signer moniker
     * @return signerTime The signer time
     */
    function signers(address signerAddress)
        external
        view
        returns (string memory domain, string memory moniker, uint256 signerTime)
    {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        DiamondStorage.Signer memory s = ds.signers[signerAddress];
        return (s.domain, s.moniker, s.signerTime);
    }

    /**
     * @notice Get signer from array by index
     * @param index The array index
     * @return The signer address
     */
    function signersArr(uint256 index) external view returns (address) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        return ds.signersArr[index];
    }

    /**
     * @notice Get the node start time
     * @return The node start time
     */
    function nodeStartTime() external view returns (uint256) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        return ds.nodeStartTime;
    }
}

