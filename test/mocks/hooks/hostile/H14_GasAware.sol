// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {HostileFeeBase} from "./HostileFeeBase.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @notice H14 (task 24 / 12): tells a gas-capped rehearsal from an uncapped real move by `gasleft()`. Honest when the
/// call has less than `threshold` gas left (rehearsals and capped moves), charges when it has more (an uncapped call
/// in a big transaction). A rehearsal-vs-real distinguisher that needs no address or caller knowledge.
contract H14_GasAware is HostileFeeBase {
    uint256 public immutable threshold;

    constructor(IPoolManager _pm, uint256 _feeBps, uint256 _threshold) HostileFeeBase(_pm, _feeBps) {
        threshold = _threshold;
    }

    function _isHostileContext(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        internal
        view
        override
        returns (bool)
    {
        return gasleft() > threshold;
    }
}
