// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../libraries/DiamondStorage.sol";
import "../interfaces/OnChainData.sol";
import "../interfaces/IDestinationContract.sol";
import "../interfaces/IWalletFacet.sol";

/**
 * @title CrossChainFacet
 * @notice Cross-chain messaging functions for PortContract
 * @dev This facet is upgradeable via diamondCut
 */
contract CrossChainFacet {
    using DiamondStorage for DiamondStorage.AppStorage;

    event BridgeSwapOutData(
        address sender,
        address destination,
        string startChain,
        string endChain,
        uint256 transferAmount,
        address trigger,
        OnChainData data
    );

event BridgeSwapInData(
        string startChain,
        address sender,
        address destination,
        OnChainData data
    );

    /**
     * @notice User sends a cross-chain message
     * @param sender The sender address
     * @param destination The destination contract address
     * @param data The message data
     * @param endChain The destination chain name
     */
    function outboundMessage(
        address sender,
        address destination,
        OnChainData calldata data,
        string calldata endChain
    ) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();

        // --- Optional source-chain gas deposit (commented out for this release; re-enable when desired) ---
        // if (msg.value > 0) {
        //     uint256 cap = block.gaslimit * tx.gasprice;
        //     uint256 toCredit = msg.value > cap ? cap : msg.value;
        //     ds.userGasBalances[sender] = ds.userGasBalances[sender] + toCredit;
        // }

        require(!ds.withdrawalRequested[sender], "Withdrawal requested: cannot send outbound messages");
        require(
            data.addresses.length <= 5,
            "Addresses array length must be <= 5"
        );
        require(data.integers.length <= 5, "Numbers array length must be <= 5");
        require(data.strings.length <= 5, "Strings array length must be <= 5");
        require(data.bools.length <= 5, "Bools array length must be <= 5");

        bool startChainIsMainnet = ds.isMainnet[ds.startChain];
        bool endChainIsMainnet = ds.isMainnet[endChain];
        require(
            startChainIsMainnet == endChainIsMainnet,
            "Cannot send messages between mainnet and testnet"
        );

        // Process outboundMessage logic (NO FEE COLLECTION - fees collected in executeInboundMessage on destination chain)
        ds.outboundIndex = ds.outboundIndex + 1;
        ds.outboundHistory[ds.outboundIndex].sender = sender;
        ds.outboundHistory[ds.outboundIndex].feeAmount = 0; // No fee collected in outbound
        ds.outboundHistory[ds.outboundIndex].destination = destination;
        ds.outboundHistory[ds.outboundIndex].chain = endChain;
        ds.outboundHistory[ds.outboundIndex].OPCode = "BRIDGEMESSAGEOUT";

        emit BridgeSwapOutData(
            sender,
            destination,
            ds.startChain,
            endChain,
            0,
            msg.sender,
            data
        );
    }

    /**
     * @notice Internal function to handle inbound message
     * @param _startChain The source chain name
     * @param sender The message sender address
     * @param destination The destination contract address
     * @param data The message data
     */
    function inboundMessage(
        string memory _startChain,
        address sender,
        address destination,
        OnChainData memory data
    ) internal {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        
        ds.inboundIndex = ds.inboundIndex + 1;
        ds.inboundHistory[ds.inboundIndex].sender = sender;
        ds.inboundHistory[ds.inboundIndex].destination = destination;
        ds.inboundHistory[ds.inboundIndex].chain = _startChain;

        IDestinationContract(destination).portMessage(sender, data, _startChain);

        emit BridgeSwapInData(ds.startChain, sender, destination, data);
    }

    /**
     * @notice Node executes inbound message (cross-chain)
     * @param _startChain The source chain name
     * @param sender The message sender address
     * @param destination The destination contract address
     * @param data The message data
     * @param sigV Signature V values
     * @param sigR Signature R values
     * @param sigS Signature S values
     * @param hashes Transaction hashes
     * @dev This release: TAO fee and mintReward commented out; only ETH gas reimbursement from user's balance on destination.
     */
    /// Retired (audit AUD-11): its signature check accepted any existing
    /// signature of a signer, over a hash the caller chose, so a stranger who
    /// made itself a signer could relay fake messages and charge their gas to
    /// any user's balance.
    function executeInboundMessage(
        string memory,
        address,
        address,
        OnChainData memory,
        uint8[] memory,
        bytes32[] memory,
        bytes32[] memory,
        bytes32[] memory
    ) external {
        revert("CrossChainFacet: the legacy bridge is retired (AUD-11)");
    }
}

