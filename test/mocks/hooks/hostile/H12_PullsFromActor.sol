// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IMsgSender} from "@uniswap/v4-periphery/src/interfaces/IMsgSender.sol";
import {ERC20} from "solmate/src/tokens/ERC20.sol";

/// @notice H12 (limit L10): on every add it pulls `pull` of token0 from the REAL actor behind the router
/// (`IMsgSender(sender).msgSender()`) with transferFrom. An actor with no balance/allowance makes the add revert.
contract H12_PullsFromActor is BaseHook {
    uint256 public immutable pull;

    constructor(IPoolManager _pm, uint256 _pull) BaseHook(_pm) {
        pull = _pull;
    }

    function getHookPermissions() public pure override returns (Hooks.Permissions memory p) {
        p.beforeAddLiquidity = true;
    }

    function _beforeAddLiquidity(address sender, PoolKey calldata key, ModifyLiquidityParams calldata, bytes calldata)
        internal
        override
        returns (bytes4)
    {
        address actor = IMsgSender(sender).msgSender();
        ERC20(address(uint160(key.currency0.toId()))).transferFrom(actor, address(this), pull);
        return this.beforeAddLiquidity.selector;
    }
}
