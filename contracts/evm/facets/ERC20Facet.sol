// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import "../libraries/DiamondStorage.sol";

/**
 * @title ERC20Facet
 * @notice ERC20 token functionality using OpenZeppelin patterns with Diamond Storage
 * @dev This facet is upgradeable via diamondCut
 *      Uses OpenZeppelin validation patterns but with Diamond Storage for state
 *      Since _mint is not used in PortContract, it's not implemented here
 */
contract ERC20Facet is IERC20, IERC20Metadata, IERC20Errors {
    using DiamondStorage for DiamondStorage.AppStorage;

    /**
     * @dev Returns the name of the token.
     */
    function name() public view virtual override returns (string memory) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        return ds._name;
    }

    /**
     * @dev Returns the symbol of the token, usually a shorter version of the name.
     */
    function symbol() public view virtual override returns (string memory) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        return ds._symbol;
    }

    /**
     * @dev Returns the number of decimals used to get its user representation.
     */
    function decimals() public view virtual override returns (uint8) {
        return 18;
    }

    /**
     * @dev See {IERC20-totalSupply}.
     */
    function totalSupply() public view virtual override returns (uint256) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        return ds.totalSupply;
    }

    /**
     * @dev See {IERC20-balanceOf}.
     */
    function balanceOf(address account) public view virtual override returns (uint256) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        return ds.balances[account];
    }

    /**
     * @dev See {IERC20-transfer}.
     *
     * Requirements:
     * - `to` cannot be the zero address.
     * - the caller must have a balance of at least `value`.
     */
    function transfer(address to, uint256 value) public virtual override returns (bool) {
        address owner = msg.sender;
        _transfer(owner, to, value);
        return true;
    }

    /**
     * @dev See {IERC20-allowance}.
     */
    function allowance(address owner, address spender) public view virtual override returns (uint256) {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        return ds.allowances[owner][spender];
    }

    /**
     * @dev See {IERC20-approve}.
     *
     * NOTE: If `value` is the maximum `uint256`, the allowance is not updated on
     * `transferFrom`. This is semantically equivalent to an infinite approval.
     *
     * Requirements:
     * - `spender` cannot be the zero address.
     */
    function approve(address spender, uint256 value) public virtual override returns (bool) {
        address owner = msg.sender;
        _approve(owner, spender, value);
        return true;
    }

    /**
     * @dev See {IERC20-transferFrom}.
     *
     * Requirements:
     * - `from` and `to` cannot be the zero address.
     * - `from` must have a balance of at least `value`.
     * - the caller must have allowance for ``from``'s tokens of at least `value`.
     */
    function transferFrom(address from, address to, uint256 value) public virtual override returns (bool) {
        address spender = msg.sender;
        _spendAllowance(from, spender, value);
        _transfer(from, to, value);
        return true;
    }

    /**
     * @dev Atomically increases the allowance granted to `spender` by the caller.
     *
     * This is an alternative to {approve} that can be used as a mitigation for
     * problems described in {IERC20-approve}.
     *
     * Emits an {Approval} event indicating the updated allowance.
     *
     * Requirements:
     * - `spender` cannot be the zero address.
     */
    function increaseAllowance(address spender, uint256 addedValue) public virtual returns (bool) {
        address owner = msg.sender;
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        uint256 currentAllowance = ds.allowances[owner][spender];
        _approve(owner, spender, currentAllowance + addedValue);
        return true;
    }

    /**
     * @dev Atomically decreases the allowance granted to `spender` by the caller.
     *
     * This is an alternative to {approve} that can be used as a mitigation for
     * problems described in {IERC20-approve}.
     *
     * Emits an {Approval} event indicating the updated allowance.
     *
     * Requirements:
     * - `spender` cannot be the zero address.
     * - `spender` must have allowance for the caller of at least `subtractedValue`.
     */
    function decreaseAllowance(address spender, uint256 subtractedValue) public virtual returns (bool) {
        address owner = msg.sender;
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        uint256 currentAllowance = ds.allowances[owner][spender];
        if (currentAllowance < subtractedValue) {
            revert ERC20InsufficientAllowance(spender, currentAllowance, subtractedValue);
        }
        unchecked {
            _approve(owner, spender, currentAllowance - subtractedValue);
        }
        return true;
    }

    /**
     * @dev Moves a `value` amount of tokens from `from` to `to`.
     *
     * This internal function is equivalent to {transfer}, and can be used to
     * e.g. implement automatic token fees, slashing mechanisms, etc.
     *
     * Emits a {Transfer} event.
     *
     * Requirements:
     * - `from` cannot be the zero address.
     * - `to` cannot be the zero address.
     * - `from` must have a balance of at least `value`.
     */
    function _transfer(address from, address to, uint256 value) internal virtual {
        if (from == address(0)) {
            revert ERC20InvalidSender(address(0));
        }
        if (to == address(0)) {
            revert ERC20InvalidReceiver(address(0));
        }
        
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        uint256 fromBalance = ds.balances[from];
        if (fromBalance < value) {
            revert ERC20InsufficientBalance(from, fromBalance, value);
        }
        
        unchecked {
            // Overflow not possible: value <= fromBalance <= totalSupply.
            ds.balances[from] = fromBalance - value;
            // Overflow not possible: balance + value is at most totalSupply, which we know fits into a uint256.
            ds.balances[to] += value;
        }
        
        emit Transfer(from, to, value);
    }

    /**
     * @dev Sets `value` as the allowance of `spender` over the `owner`'s tokens.
     *
     * This internal function is equivalent to `approve`, and can be used to
     * e.g. set automatic allowances for certain subsystems, etc.
     *
     * Emits an {Approval} event.
     *
     * Requirements:
     * - `owner` cannot be the zero address.
     * - `spender` cannot be the zero address.
     */
    function _approve(address owner, address spender, uint256 value) internal virtual {
        if (owner == address(0)) {
            revert ERC20InvalidApprover(address(0));
        }
        if (spender == address(0)) {
            revert ERC20InvalidSpender(address(0));
        }
        
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        ds.allowances[owner][spender] = value;
        emit Approval(owner, spender, value);
    }

    /**
     * @dev Updates `owner`'s allowance for `spender` based on spent `value`.
     *
     * Does not update the allowance value in case of infinite allowance.
     * Revert if not enough allowance is available.
     *
     * Does not emit an {Approval} event.
     */
    function _spendAllowance(address owner, address spender, uint256 value) internal virtual {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        uint256 currentAllowance = ds.allowances[owner][spender];
        if (currentAllowance != type(uint256).max) {
            if (currentAllowance < value) {
                revert ERC20InsufficientAllowance(spender, currentAllowance, value);
            }
            unchecked {
                _approve(owner, spender, currentAllowance - value);
            }
        }
    }

    /**
     * @dev Initialize ERC20 name and symbol (for proxy initialization)
     * @param name_ Token name
     * @param symbol_ Token symbol
     */
    function initializeERC20(string memory name_, string memory symbol_) external {
        DiamondStorage.AppStorage storage ds = DiamondStorage.getStorage();
        require(bytes(ds._name).length == 0, "ERC20Facet: Already initialized");
        ds._name = name_;
        ds._symbol = symbol_;
    }
}

