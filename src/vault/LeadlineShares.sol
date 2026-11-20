// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @title LeadlineShares
/// @notice Vault share token. Only the vault that deployed it can mint or burn. Kept separate from the vault so the
/// vault's runtime code stays under EIP-170.
contract LeadlineShares is ERC20 {
    address public immutable vault;

    error OnlyVault();

    constructor(string memory name_, string memory symbol_) ERC20(name_, symbol_) {
        vault = msg.sender;
    }

    function mint(address to, uint256 amount) external {
        if (msg.sender != vault) revert OnlyVault();
        _mint(to, amount);
    }

    /// @dev The vault burns the caller's own shares on withdraw (no allowance needed: the vault only ever passes the
    /// address that called it).
    function burn(address from, uint256 amount) external {
        if (msg.sender != vault) revert OnlyVault();
        _burn(from, amount);
    }
}
