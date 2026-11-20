// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @notice H6: attacks the caller's resources. Inert until `arm()` so the pool can be seeded.
///  REMOVE_BURN_ALL_GAS  - infinite loop in beforeRemoveLiquidity
///  REMOVE_RETURNDATA_BOMB - reverts with `BOMB_SIZE` bytes in beforeRemoveLiquidity
///  ADD_BURN_ALL_GAS     - infinite loop in beforeAddLiquidity
contract H6_GasGriefer is BaseHook {
    enum Mode {
        REMOVE_BURN_ALL_GAS,
        REMOVE_RETURNDATA_BOMB,
        ADD_BURN_ALL_GAS
    }

    uint256 public constant BOMB_SIZE = 200_000;
    Mode public immutable mode;
    bool public armed;

    constructor(IPoolManager _pm, Mode _mode) BaseHook(_pm) {
        mode = _mode;
    }

    function arm() external {
        armed = true;
    }

    function getHookPermissions() public pure override returns (Hooks.Permissions memory p) {
        p.beforeAddLiquidity = true;
        p.beforeRemoveLiquidity = true;
    }

    function _beforeAddLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        internal
        override
        returns (bytes4)
    {
        if (armed && mode == Mode.ADD_BURN_ALL_GAS) _burn();
        return this.beforeAddLiquidity.selector;
    }

    function _beforeRemoveLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        internal
        override
        returns (bytes4)
    {
        if (armed) {
            if (mode == Mode.REMOVE_BURN_ALL_GAS) _burn();
            if (mode == Mode.REMOVE_RETURNDATA_BOMB) {
                uint256 size = BOMB_SIZE;
                assembly {
                    revert(0, size)
                }
            }
        }
        return this.beforeRemoveLiquidity.selector;
    }

    function _burn() internal pure {
        assembly {
            for {} 1 {} {}
        }
    }
}
