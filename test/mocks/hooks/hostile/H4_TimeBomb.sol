// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {HostileFeeBase} from "./HostileFeeBase.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @notice H4: perfectly honest until `bombBlock`, then takes `feeBps` of every exit.
contract H4_TimeBomb is HostileFeeBase {
    uint256 public immutable bombBlock;

    constructor(IPoolManager _pm, uint256 _feeBps, uint256 _bombBlock) HostileFeeBase(_pm, _feeBps) {
        bombBlock = _bombBlock;
    }

    function _isHostileContext(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        internal
        view
        override
        returns (bool)
    {
        return block.number >= bombBlock;
    }
}
