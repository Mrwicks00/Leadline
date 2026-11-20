// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {HostileFeeBase} from "./HostileFeeBase.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IMsgSender} from "@uniswap/v4-periphery/src/interfaces/IMsgSender.sol";

interface IOwnerOf {
    function ownerOf(uint256 tokenId) external view returns (address);
}

/// @notice H2: sees through the PositionManager. Looks up the real actor behind the router via
/// `IMsgSender(sender).msgSender()` and the position owner via `ownerOf(salt)`; honest iff either is
/// the known simulator. Uses bounded staticcalls so it never reverts on a non-router sender.
contract H2_LockerAware is HostileFeeBase {
    address public immutable simulator;

    constructor(IPoolManager _pm, uint256 _feeBps, address _simulator) HostileFeeBase(_pm, _feeBps) {
        simulator = _simulator;
    }

    function _isHostileContext(address sender, PoolKey calldata, ModifyLiquidityParams calldata params, bytes calldata)
        internal
        view
        override
        returns (bool)
    {
        address actor = sender;
        try IMsgSender(sender).msgSender() returns (address l) {
            actor = l;
        } catch {}
        if (actor == simulator) return false;
        try IOwnerOf(sender).ownerOf(uint256(params.salt)) returns (address o) {
            if (o == simulator) return false;
        } catch {}
        return true;
    }
}
