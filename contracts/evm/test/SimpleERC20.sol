// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

/// -----------------------------------------------------------------------
///  Simple, standards‑compliant ERC‑20 (OpenZeppelin‑style, no import)
///  + debug event for allowance lookup
/// -----------------------------------------------------------------------
contract SimpleERC20 {
    string public name;
    string public symbol;
    uint8  public decimals;
    uint256 public totalSupply;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);
    /// extra event for debugging who calls `transferFrom`
    event AllowanceCheck(address indexed owner, address indexed spender, uint256 currentAllowance);

    constructor(string memory _name, string memory _symbol, uint8 _decimals) {
        name     = _name;
        symbol   = _symbol;
        decimals = _decimals;
        _mint(msg.sender, 1e24); // mint 1 000 000 * 1e18
    }

    // --------------------------------------------------------------------
    //  Public ERC‑20 API
    // --------------------------------------------------------------------
    function transfer(address to, uint256 amount) external returns (bool) {
        _transfer(msg.sender, to, amount);
        return true;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 currentAllowance = allowance[from][msg.sender];
        emit AllowanceCheck(from, msg.sender, currentAllowance); // <-- log who’s being checked

        require(currentAllowance >= amount, "ERC20: insufficient allowance");
        unchecked {
            allowance[from][msg.sender] = currentAllowance - amount;
        }
        _transfer(from, to, amount);
        return true;
    }

    // --------------------------------------------------------------------
    //  Mint helper (for test networks)
    // --------------------------------------------------------------------
    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    // --------------------------------------------------------------------
    //  EIP-3009: transfer with authorization
    //
    //  Required by x402. The facilitator never holds the payer's key — it
    //  receives a signed authorization and settles by calling
    //  transferWithAuthorization here. Without it the HTTP 402 challenge is
    //  issued correctly and then every payment fails at settlement, which is
    //  invisible until a client actually tries to pay.
    //
    //  Real USDC (Circle) implements this; this mock stands in for it on a
    //  chain where we also need to mint freely.
    // --------------------------------------------------------------------
    bytes32 public constant TRANSFER_WITH_AUTHORIZATION_TYPEHASH =
        keccak256("TransferWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)");
    bytes32 public constant RECEIVE_WITH_AUTHORIZATION_TYPEHASH =
        keccak256("ReceiveWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)");

    /// @notice authorizationState[authorizer][nonce] — true once used.
    /// A nonce is arbitrary and chosen by the payer, not sequential, so replay
    /// protection is a set membership test rather than a counter.
    mapping(address => mapping(bytes32 => bool)) public authorizationState;

    event AuthorizationUsed(address indexed authorizer, bytes32 indexed nonce);
    event AuthorizationCanceled(address indexed authorizer, bytes32 indexed nonce);

    /// @dev Computed on each call rather than cached at construction, so the
    /// separator stays correct if this ever ends up behind a fork with a
    /// different chainid. Cheap enough at this scale.
    function DOMAIN_SEPARATOR() public view returns (bytes32) {
        return keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256(bytes(name)),
                keccak256(bytes("2")),
                block.chainid,
                address(this)
            )
        );
    }

    function transferWithAuthorization(
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external {
        _requireValidAuthorization(from, nonce, validAfter, validBefore);
        _requireValidSignature(
            from,
            keccak256(abi.encode(
                TRANSFER_WITH_AUTHORIZATION_TYPEHASH, from, to, value, validAfter, validBefore, nonce
            )),
            v, r, s
        );

        authorizationState[from][nonce] = true;
        emit AuthorizationUsed(from, nonce);
        _transfer(from, to, value);
    }

    /// @notice Same as above but the caller must be the payee. Guards against a
    /// front-runner submitting someone else's authorization to a contract that
    /// reacts to being paid.
    function receiveWithAuthorization(
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external {
        require(to == msg.sender, "EIP3009: caller must be the payee");
        _requireValidAuthorization(from, nonce, validAfter, validBefore);
        _requireValidSignature(
            from,
            keccak256(abi.encode(
                RECEIVE_WITH_AUTHORIZATION_TYPEHASH, from, to, value, validAfter, validBefore, nonce
            )),
            v, r, s
        );

        authorizationState[from][nonce] = true;
        emit AuthorizationUsed(from, nonce);
        _transfer(from, to, value);
    }

    /// @notice Burn an unused authorization the payer no longer wants honoured.
    function cancelAuthorization(address authorizer, bytes32 nonce, uint8 v, bytes32 r, bytes32 s) external {
        require(!authorizationState[authorizer][nonce], "EIP3009: authorization is used");
        _requireValidSignature(
            authorizer,
            keccak256(abi.encode(
                keccak256("CancelAuthorization(address authorizer,bytes32 nonce)"), authorizer, nonce
            )),
            v, r, s
        );
        authorizationState[authorizer][nonce] = true;
        emit AuthorizationCanceled(authorizer, nonce);
    }

    function _requireValidAuthorization(
        address authorizer,
        bytes32 nonce,
        uint256 validAfter,
        uint256 validBefore
    ) internal view {
        require(block.timestamp > validAfter, "EIP3009: authorization is not yet valid");
        require(block.timestamp < validBefore, "EIP3009: authorization is expired");
        require(!authorizationState[authorizer][nonce], "EIP3009: authorization is used");
    }

    function _requireValidSignature(address signer, bytes32 structHash, uint8 v, bytes32 r, bytes32 s) internal view {
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", DOMAIN_SEPARATOR(), structHash));
        // Reject the upper half of the curve order: for every valid (v,r,s)
        // there is a second signature over the same digest, so accepting both
        // would let the same authorization be presented under two distinct
        // signatures.
        require(
            uint256(s) <= 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0,
            "EIP3009: invalid signature 's' value"
        );
        address recovered = ecrecover(digest, v, r, s);
        require(recovered != address(0) && recovered == signer, "EIP3009: invalid signature");
    }

    // --------------------------------------------------------------------
    //  Internal logic
    // --------------------------------------------------------------------
    function _transfer(address from, address to, uint256 amount) internal {
        require(to != address(0), "ERC20: transfer to the zero address");
        uint256 senderBal = balanceOf[from];
        require(senderBal >= amount, "ERC20: transfer amount exceeds balance");
        unchecked {
            balanceOf[from] = senderBal - amount;
        }
        balanceOf[to] += amount;
        emit Transfer(from, to, amount);
    }

    function _mint(address to, uint256 amount) internal {
        require(to != address(0), "ERC20: mint to the zero address");
        totalSupply += amount;
        balanceOf[to] += amount;
        emit Transfer(address(0), to, amount);
    }
}