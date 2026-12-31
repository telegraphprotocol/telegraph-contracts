// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "./DiamondStorage.sol";

/// @title LibValidatorHandoffOps
/// @notice The manager key's own operations on ValidatorRegistryFacet: the
/// manager handoff (AUD-19) and the validator's public description. A linked
/// library run through delegatecall on the diamond's storage with the
/// caller's msg.sender, exactly as the facet's own code did; apart from
/// LibValidatorSetOps only so each deploys in one transaction under EIP-7825
/// (Glamsterdam pricing on Sepolia, scripts/mainnet/check-deploy-gas.py).
library LibValidatorHandoffOps {
    // Same signatures as ValidatorRegistryFacet's, so the logs are identical.
    event ManagerHandoffProposed(address indexed managerKey, address indexed newManagerKey);
    event ManagerHandedOff(address indexed oldManagerKey, address indexed newManagerKey);
    event OperatorKeyRotated(address indexed managerKey, address indexed oldOperatorKey, address indexed newOperatorKey);
    event OperatorManagerApproved(address indexed operatorKey, address indexed managerKey);
    event ValidatorDescriptionSet(address indexed managerKey, address indexed operatorKey, Description description);

    /// Pending manager handoffs (AUD-19): manager key => the key it offered
    /// the role to. Its own storage slot, apart from AppStorage.
    bytes32 private constant HANDOFF = keccak256("telegraph.validator.manager-handoff.v1");

    struct Handoff {
        mapping(address => address) proposed;
        mapping(address => address) operatorConsent; // operator key => the manager it lets bind it
    }

    function _handoff() private pure returns (Handoff storage h) {
        bytes32 position = HANDOFF;
        assembly {
            h.slot := position
        }
    }

    /// A validator's public description, by manager key: what an explorer
    /// shows. Its own storage slot, apart from AppStorage; it moves with the
    /// manager role (acceptManager).
    bytes32 private constant DESCRIPTION = keccak256("telegraph.validator.description.v1");

    struct Description {
        string moniker; // display name
        string domain; // the node's public API, host:port: other nodes check it is alive there
        string p2pAddress; // how other nodes reach it directly (a libp2p multiaddr)
        string website;
        string securityContact; // an email or link to report a security problem with this validator
        string details;
    }

    struct Descriptions {
        mapping(address => Description) byManager;
    }

    function _descriptions() private pure returns (Descriptions storage d) {
        bytes32 position = DESCRIPTION;
        assembly {
            d.slot := position
        }
    }

    /// @notice Sets the caller's validator description, replacing every field;
    /// only a registered manager key (Ahmed, 2026-10-22: the old signer's
    /// domain and moniker, plus the rest, editable by the manager key). Each
    /// is bounded so one profile cannot make every reader pay for megabytes.
    function setDescription(Description calldata d) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        DiamondStorage.ValidatorProfile storage p = ds.validatorsByManager[msg.sender];
        require(p.managerKey == msg.sender, "not a registered manager");
        require(
            bytes(d.moniker).length <= 70 && bytes(d.domain).length <= 255 && bytes(d.p2pAddress).length <= 255
                && bytes(d.website).length <= 140 && bytes(d.securityContact).length <= 140
                && bytes(d.details).length <= 280,
            "description too long"
        );
        _descriptions().byManager[msg.sender] = d;
        emit ValidatorDescriptionSet(msg.sender, p.operatorKey, d);
    }

    function description(address managerKey) external view returns (Description memory) {
        return _descriptions().byManager[managerKey];
    }

    /// @notice rotateOperatorKey's body: the manager binds its validator to a
    /// new operator (hot) key.
    function rotateOperatorKey(address newOperatorKey) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        DiamondStorage.ValidatorProfile storage p = ds.validatorsByManager[msg.sender];
        require(p.managerKey == msg.sender, "not a registered manager");
        require(newOperatorKey != address(0), "zero operator");
        require(ds.operatorToManager[newOperatorKey] == address(0), "operator key already bound");
        require(
            newOperatorKey == msg.sender || ds.validatorsByManager[newOperatorKey].managerKey == address(0),
            "operator key is a manager"
        );
        useOperatorConsent(newOperatorKey);

        address old = p.operatorKey;
        delete ds.operatorToManager[old];
        p.operatorKey = newOperatorKey;
        ds.operatorToManager[newOperatorKey] = msg.sender;
        emit OperatorKeyRotated(msg.sender, old, newOperatorKey);
    }

    /// @notice The caller, as an operator key, lets `managerKey` bind it once
    /// (zero withdraws): else any manager could take a key that is not theirs.
    function approveOperatorManager(address managerKey) external {
        _handoff().operatorConsent[msg.sender] = managerKey;
        emit OperatorManagerApproved(msg.sender, managerKey);
    }

    /// A key that is its own manager consents by sending the transaction.
    function useOperatorConsent(address operatorKey) internal {
        if (operatorKey == msg.sender) return;
        Handoff storage h = _handoff();
        require(h.operatorConsent[operatorKey] == msg.sender, "operator has not approved this manager");
        delete h.operatorConsent[operatorKey];
    }

    /// BLS pubkeys held by a profile, by keccak256(pubkey): one key backs one
    /// seat (GHSA-5fwc). Its own storage slot, apart from AppStorage.
    bytes32 private constant BLS_KEYS = keccak256("telegraph.validator.bls-key.v1");

    struct BlsKeys {
        mapping(bytes32 => bool) used;
    }

    function _blsKeys() private pure returns (BlsKeys storage k) {
        bytes32 position = BLS_KEYS;
        assembly {
            k.slot := position
        }
    }

    function claimKey(bytes calldata blsPubkey) internal {
        BlsKeys storage k = _blsKeys();
        require(!k.used[keccak256(blsPubkey)], "bls key in use");
        k.used[keccak256(blsPubkey)] = true;
    }

    /// Marks the keys seated before `used` existed; safe to run again.
    function backfillKeys() internal {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        BlsKeys storage k = _blsKeys();
        for (uint256 i = 0; i < ds.validatorList.length; i++) {
            k.used[keccak256(ds.validatorsByManager[ds.validatorList[i]].blsPubkey)] = true;
        }
    }

    /// A manager leaving (withdraw or eviction) or re-registering takes its stale
    /// offer with it: a pending handoff that outlives the validator lets the old
    /// nominee accept into the NEW stake on re-registration (report 2026-12-23,
    /// Juhan F-02 / Aghazie F2).
    /// Call before the profile is deleted: it frees the profile's BLS key.
    function clear(address managerKey) internal {
        delete _blsKeys().used[keccak256(DiamondStorage.getStorage().validatorsByManager[managerKey].blsPubkey)];
        delete _handoff().proposed[managerKey];
        delete _descriptions().byManager[managerKey];
    }

    function proposedManager(address managerKey) external view returns (address) {
        return _handoff().proposed[managerKey];
    }

    /// @notice AUD-19: the manager role was fixed to the registering key, so a
    /// validator registered from a key later retired could never be managed
    /// again. Its manager offers the role to `newManagerKey` (zero withdraws
    /// the offer); the role moves when that key accepts.
    function proposeManager(address newManagerKey) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        require(ds.validatorsByManager[msg.sender].managerKey == msg.sender, "not a registered manager");
        require(newManagerKey != msg.sender, "already the manager");
        _handoff().proposed[msg.sender] = newManagerKey;
        emit ManagerHandoffProposed(msg.sender, newManagerKey);
    }

    /// @notice Takes the manager role `oldManagerKey` offered the caller: its
    /// profile, stake and seat move to the caller, which must manage no other
    /// validator. Neither key may have an unbonding claim pending, so no claim
    /// is left behind or applied to the wrong profile. The seat keeps its bit
    /// and key; Validator_Set_ID follows the new manager at the next boundary.
    function acceptManager(address oldManagerKey) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        Handoff storage h = _handoff();
        require(msg.sender != address(0) && h.proposed[oldManagerKey] == msg.sender, "no handoff offered to the caller");
        DiamondStorage.ValidatorProfile storage p = ds.validatorsByManager[oldManagerKey];
        require(p.managerKey == oldManagerKey, "not a registered manager");
        require(ds.validatorsByManager[msg.sender].managerKey == address(0), "already a manager");
        require(
            ds.operatorToManager[msg.sender] == address(0) || p.operatorKey == msg.sender, "manager key is an operator"
        );
        require(
            ds.pendingUnbonds[oldManagerKey].amount == 0 && ds.pendingUnbonds[msg.sender].amount == 0,
            "settle the pending unbond first"
        );
        delete h.proposed[oldManagerKey];
        delete h.proposed[msg.sender]; // an offer it made with no profile, before the leave-time clear existed

        ds.validatorsByManager[msg.sender] = p;
        ds.validatorsByManager[msg.sender].managerKey = msg.sender;
        ds.operatorToManager[p.operatorKey] = msg.sender;
        delete ds.validatorsByManager[oldManagerKey];
        Descriptions storage d = _descriptions();
        d.byManager[msg.sender] = d.byManager[oldManagerKey];
        delete d.byManager[oldManagerKey];

        for (uint256 i = 0; i < ds.validatorList.length; i++) {
            if (ds.validatorList[i] == oldManagerKey) {
                ds.validatorList[i] = msg.sender;
                break;
            }
        }
        // The seat keeps its bit and BLS key, so validatorSetId stays until the
        // next boundary: rewriting it here voids in-flight signatures (GHSA-gcx4).
        for (uint256 i = 0; i < ds.activeSet.length; i++) {
            if (ds.activeSet[i] == oldManagerKey) {
                ds.activeSet[i] = msg.sender;
                break;
            }
        }
        emit ManagerHandedOff(oldManagerKey, msg.sender);
    }
}
