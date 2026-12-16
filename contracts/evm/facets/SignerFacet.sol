// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "@openzeppelin/contracts/utils/Address.sol";
import "../libraries/LibDiamond.sol";
import "../libraries/DiamondStorage.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/**
 * @title SignerFacet
 * @notice Signer management functions for PortContract
 * @dev This facet is upgradeable via diamondCut
 */
contract SignerFacet {
    using DiamondStorage for DiamondStorage.AppStorage;
    using Address for address payable;

    event NewSigner(address signer, string domain);
    event SignerRemoved(address signer);

    /**
     * @notice Super admin adds a signer
     * @param _signer The signer address
     * @param _domain The signer domain
     * @param _moniker The signer moniker
     */
    function superAdminAddSigner(
        address _signer,
        string memory _domain,
        string memory _moniker
    ) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();
        
        if (ds.signersArr.length == 0 || ds.nodeStartTime == 0) {
            ds.nodeStartTime = block.timestamp;
        }
        ds.isValidSigner[_signer] = true;
        ds.signersArr.push(_signer);
        ds.signers[_signer].signerTime = block.timestamp;
        ds.signers[_signer].domain = _domain;
        ds.signers[_signer].moniker = _moniker;

        emit NewSigner(_signer, _domain);
    }

    /**
     * @notice Super admin removes a signer
     * @param _signer The signer address to remove
     */
    function superAdminRemoveSigner(address _signer) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();
        require(ds.isValidSigner[_signer], "Signer not valid or already removed");

        ds.isValidSigner[_signer] = false;

        for (uint i = 0; i < ds.signersArr.length; i++) {
            if (ds.signersArr[i] == _signer) {
                ds.signersArr[i] = ds.signersArr[ds.signersArr.length - 1];
                ds.signersArr.pop();
                break;
            }
        }

        if (ds.signersArr.length == 0) {
            ds.nodeStartTime = 0;
        } else {
            // Recalculate nodeStartTime to earliest signerTime among remaining signers
            uint256 earliestTime = type(uint256).max;
            for (uint i = 0; i < ds.signersArr.length; i++) {
                if (ds.signers[ds.signersArr[i]].signerTime < earliestTime) {
                    earliestTime = ds.signers[ds.signersArr[i]].signerTime;
                }
            }
            ds.nodeStartTime = earliestTime;
        }

        delete ds.signers[_signer];

        emit SignerRemoved(_signer);
    }

    /**
     * @notice Super admin empties all signers
     */
    function superAdminEmptySigners() external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        LibDiamond.enforceIsContractOwner();
        
        for (uint i = 0; i < ds.signersArr.length; i++) {
            ds.isValidSigner[ds.signersArr[i]] = false;
        }

        delete ds.signersArr;
        ds.nodeStartTime = 0;
    }

    /**
     * @notice Add a signer (with entry fee and signature verification)
     * @param _signer The signer address
     * @param _feeAddress The fee address (must be address(0) for ETH)
     * @param _domain The signer domain
     * @param _moniker The signer moniker
     * @param sigV Signature V values
     * @param sigR Signature R values
     * @param sigS Signature S values
     * @param hashes Transaction hashes
     */
    /// Retired (audit AUD-11). It accepted any existing signature of a signer,
    /// over any hash the caller chose: a signer's public transaction made a
    /// stranger a signer, and with no signers it needed no signature at all.
    /// Owners add signers with superAdminAddSigner.
    function addSigner(
        address,
        address,
        string memory,
        string memory,
        uint8[] memory,
        bytes32[] memory,
        bytes32[] memory,
        bytes32[] memory
    ) external payable {
        revert("SignerFacet: addSigner is retired (AUD-11); owners use superAdminAddSigner");
    }

    /**
     * @notice Remove yourself as a signer (self-removal).
     *         Admins use superAdminRemoveSigner for forced removal.
     * @param _signer The signer address to remove (must be msg.sender)
     */
    function removeSigner(address _signer) external {
        require(msg.sender == _signer, "Signer can only remove themselves");
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        
        require(ds.isValidSigner[_signer], "Signer not valid");
        ds.isValidSigner[_signer] = false;

        for (uint i = 0; i < ds.signersArr.length; i++) {
            if (ds.signersArr[i] == _signer) {
                ds.signersArr[i] = ds.signersArr[ds.signersArr.length - 1];
                ds.signersArr.pop();
                break;
            }
        }

        if (ds.signersArr.length == 0) {
            ds.nodeStartTime = 0;
        } else {
            uint256 earliestTime = type(uint256).max;
            for (uint i = 0; i < ds.signersArr.length; i++) {
                if (ds.signers[ds.signersArr[i]].signerTime < earliestTime) {
                    earliestTime = ds.signers[ds.signersArr[i]].signerTime;
                }
            }
            ds.nodeStartTime = earliestTime;
        }

        delete ds.signers[_signer];
        emit SignerRemoved(_signer);
    }

    /**
     * @notice Get all signers
     * @return Array of signer addresses
     */
    function getSigners() external view returns (address[] memory) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        return ds.signersArr;
    }
}

