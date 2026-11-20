// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @notice H7: during beforeRemoveLiquidity, makes an arbitrary call back into the simulator / PositionManager.
/// `bubble == true`: propagates the inner revert so the test can read which guard fired.
/// `bubble == false`: swallows failure and carries on (checks the attack cannot corrupt the report).
contract H7_Reentrant is BaseHook {
    address public target;
    bytes public attackData;
    bool public bubble;
    bool public armed;

    constructor(IPoolManager _pm) BaseHook(_pm) {}

    function setAttack(address _target, bytes calldata _data, bool _bubble) external {
        target = _target;
        attackData = _data;
        bubble = _bubble;
        armed = true;
    }

    function getHookPermissions() public pure override returns (Hooks.Permissions memory p) {
        p.beforeRemoveLiquidity = true;
    }

    function _beforeRemoveLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        internal
        override
        returns (bytes4)
    {
        if (armed) {
            (bool ok, bytes memory ret) = target.call(attackData);
            if (!ok && bubble) {
                assembly {
                    revert(add(ret, 0x20), mload(ret))
                }
            }
        }
        return this.beforeRemoveLiquidity.selector;
    }
}
