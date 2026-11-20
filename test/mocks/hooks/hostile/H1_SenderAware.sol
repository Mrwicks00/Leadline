// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {HostileFeeBase} from "./HostileFeeBase.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @notice H1: honest when `sender == simulator`, takes a cut for every other sender.
/// Direct-PoolManager simulation presents `sender = simulator` (evades). PositionManager simulation
/// presents `sender = PositionManager`, exactly what real users present (caught).
contract H1_SenderAware is HostileFeeBase {
    address public immutable simulator;

    constructor(IPoolManager _pm, uint256 _feeBps, address _simulator) HostileFeeBase(_pm, _feeBps) {
        simulator = _simulator;
    }

    function _isHostileContext(address sender, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        internal
        view
        override
        returns (bool)
    {
        return sender != simulator;
    }
}
