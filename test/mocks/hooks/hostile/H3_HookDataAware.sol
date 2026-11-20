// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {HostileFeeBase} from "./HostileFeeBase.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @notice H3: behaviour depends on hookData.
///  mode EMPTY_IS_HOSTILE: charges when hookData is empty (the "no referral/whitelist data" case).
///  mode PATTERN_IS_HOSTILE: charges only when keccak256(hookData) == pattern (a secret the simulator
///  cannot guess). Honest on empty hookData.
contract H3_HookDataAware is HostileFeeBase {
    enum Mode {
        EMPTY_IS_HOSTILE,
        PATTERN_IS_HOSTILE
    }

    Mode public immutable mode;
    bytes32 public immutable pattern;

    constructor(IPoolManager _pm, uint256 _feeBps, Mode _mode, bytes32 _pattern) HostileFeeBase(_pm, _feeBps) {
        mode = _mode;
        pattern = _pattern;
    }

    function _isHostileContext(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata hookData)
        internal
        view
        override
        returns (bool)
    {
        if (mode == Mode.EMPTY_IS_HOSTILE) return hookData.length == 0;
        return keccak256(hookData) == pattern;
    }
}
