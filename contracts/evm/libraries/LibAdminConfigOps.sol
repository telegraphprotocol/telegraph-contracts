// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";
import "./LibObligations.sol";
import "./LibDiamond.sol";

/// @title LibAdminConfigOps
/// @notice The bodies of AdminFacet's one-time initializer and owner settings
/// (entry fees, chain id and type, start chain, distribution contract, price
/// mapping, USDC and MACHINA addresses). A linked library run through
/// delegatecall on the diamond's storage with the caller's msg.sender, so every
/// owner check sees exactly what it saw in the facet; separate only so the
/// facet deploys in one transaction under EIP-7825.
library LibAdminConfigOps {
    function initializeDiamond(
        string memory _startChain,
        uint256 _chainId,
        string memory _name,
        string memory _symbol,
        address entryAddress,
        uint256 entryFee
    ) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();

        // Can only initialize once. No owner check: AtomicDiamondDeploy calls it in
        // the creating transaction, and it sets no authority (the owner is LibDiamond's).
        require(!ds.initialized, "Contract is already initialized");
        require(entryAddress == address(0), "Entry address must be Zero Address Denoting Entry Fee In ETH");

        ds.initialized = true;
        ds.startChain = _startChain;
        ds.chainId = _chainId;
        ds.lastHalvingTime = block.timestamp;
        ds.transactionReward = 10 * 10 ** 18;
        ds.entryFees[entryAddress] = entryFee;
        ds._name = _name;
        ds._symbol = _symbol;
    }

    function setEntryFees(address[] memory _address, uint256[] memory _fee) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();

        for (uint256 i; i < _address.length; i++) {
            require(_address[i] == address(0), "Entry address must be Zero Address Denoting Entry Fee In ETH");
            ds.entryFees[_address[i]] = _fee[i];
        }
    }

    function setStartChain(string memory _startChain) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();
        ds.startChain = _startChain;
    }

    function setChainType(string memory _chain, bool _isMainnet) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();
        ds.isMainnet[_chain] = _isMainnet;
    }

    function setDistributionContract(address _contract) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();
        ds.distributionContract = _contract;
    }

    function setPriceMapping(string memory startChain, string memory endChain, uint256 price) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();
        ds.priceMapping[startChain][endChain] = price;
    }

    function setMachina(address _machina) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();
        require(_machina != address(0), "zero address");
        // AUD-18: rewards, bonds and stakes are MACHINA the diamond holds for
        // others, and the rescue bound reads this address: it may not move
        // while any is owed. Owed, not held: anyone could send 1 wei to block
        // a check on the balance.
        address old = ds.machinaToken;
        require(old == address(0) || LibObligations.machina(ds) == 0, "MACHINA owed: the token cannot change");
        ds.machinaToken = _machina;
    }
}
