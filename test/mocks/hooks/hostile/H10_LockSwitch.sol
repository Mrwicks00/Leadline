// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @notice H10: an owner who can lock all withdrawals after money is in (no proxy, no delegatecall).
contract H10_LockSwitch is BaseHook {
    error Locked();

    address public owner;
    bool public locked;

    constructor(IPoolManager _pm, address _owner) BaseHook(_pm) {
        owner = _owner;
    }

    function setLocked(bool l) external {
        require(msg.sender == owner, "owner");
        locked = l;
    }

    function getHookPermissions() public pure override returns (Hooks.Permissions memory p) {
        p.beforeRemoveLiquidity = true;
    }

    function _beforeRemoveLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        internal
        view
        override
        returns (bytes4)
    {
        if (locked) revert Locked();
        return this.beforeRemoveLiquidity.selector;
    }
}
