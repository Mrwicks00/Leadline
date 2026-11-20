// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @notice Withdrawals revert in beforeRemoveLiquidity. `lockUntilBlock == type(uint256).max` is the
/// unconditional lock; otherwise removal is locked while `block.number < lockUntilBlock`.
contract ExitLockHook is BaseHook {
    error ExitLocked(uint256 untilBlock);

    uint256 public immutable lockUntilBlock;

    constructor(IPoolManager _pm, uint256 _lockUntilBlock) BaseHook(_pm) {
        lockUntilBlock = _lockUntilBlock;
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
        if (block.number < lockUntilBlock) revert ExitLocked(lockUntilBlock);
        return this.beforeRemoveLiquidity.selector;
    }
}
