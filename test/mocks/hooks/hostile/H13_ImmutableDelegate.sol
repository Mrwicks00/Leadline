// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

contract H13_Lib {
    function check() external pure returns (bool) {
        return true;
    }
}

/// @notice H13 (limit L9): an honest hook that DELEGATECALLs an immutable library (no proxy slot, no admin). Our
/// bytecode scan sees a bare DELEGATECALL and tiers it T3, like real hooks such as BunniHook and EulerSwap.
contract H13_ImmutableDelegate is BaseHook {
    address public immutable lib;

    constructor(IPoolManager _pm, address _lib) BaseHook(_pm) {
        lib = _lib;
    }

    function getHookPermissions() public pure override returns (Hooks.Permissions memory p) {
        p.beforeRemoveLiquidity = true;
    }

    function _beforeRemoveLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        internal
        override
        returns (bytes4)
    {
        (bool ok,) = lib.delegatecall(abi.encodeCall(H13_Lib.check, ()));
        require(ok, "lib");
        return this.beforeRemoveLiquidity.selector;
    }
}
