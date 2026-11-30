// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {IERC6909Claims} from "@uniswap/v4-core/src/interfaces/external/IERC6909Claims.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TransientStateLibrary} from "@uniswap/v4-core/src/libraries/TransientStateLibrary.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";

import {ExitReport, Verdict, Path, ExitPath, RehearseParams} from "../types/ExitReport.sol";
import {ExitRehearsal} from "./ExitRehearsal.sol";
import {ExitMath} from "./ExitMath.sol";
import {Rehearser} from "./Rehearser.sol";
import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";

/// @title ExitSimulator
/// @notice Public, stateless rehearsal service (registry, bots, frontends). See ExitRehearsal for the mechanism.
/// The actor hooks see is THIS contract; for a rehearsal as a specific actor, that actor must inherit ExitRehearsal
/// (the vault does). A rehearsal is a statement about NOW, for THIS actor (docs/THREAT_MODEL.md).
contract ExitSimulator is ExitRehearsal, IUnlockCallback {
    error OnlyPoolManager();
    error Reentrancy();
    error NotSimulating();
    error ZeroAddress();

    IPoolManager public immutable poolManager;
    IPositionManager public immutable positionManager;
    /// @notice Implementation every one-off rehearser clones (see Rehearser).
    address public immutable rehearserImpl;
    bytes32 internal constant GUARD_SLOT = keccak256("leadline.simulator.guard");

    constructor(IPoolManager _poolManager, IPositionManager _positionManager, uint256 _maxGasPerPhase)
        ExitRehearsal(_maxGasPerPhase, ExitMath(address(0)))
    {
        if (address(_poolManager) == address(0) || address(_positionManager) == address(0) || _maxGasPerPhase == 0) {
            revert ZeroAddress();
        }
        poolManager = _poolManager;
        positionManager = _positionManager;
        rehearserImpl = address(new Rehearser(_poolManager, _positionManager, _maxGasPerPhase));
    }

    function _pm() internal view override returns (IPoolManager) {
        return poolManager;
    }

    function _posm() internal view override returns (IPositionManager) {
        return positionManager;
    }

    modifier nonReentrant() {
        bytes32 slot = GUARD_SLOT;
        uint256 locked;
        assembly {
            locked := tload(slot)
        }
        if (locked != 0) revert Reentrancy();
        assembly {
            tstore(slot, 1)
        }
        _;
        assembly {
            tstore(slot, 0)
        }
    }


    /// @notice Rehearse deposit + one kind of withdrawal. Never changes persistent state. Runs from a fresh one-off
    /// rehearser (funded by a reverted PoolManager borrow), so the actor hooks see can't be whitelisted in advance.
    function rehearse(RehearseParams calldata p, Path path, ExitPath exitPath)
        external
        nonReentrant
        returns (ExitReport memory)
    {
        return Rehearser(payable(Clones.clone(rehearserImpl))).rehearse(p, path, exitPath);
    }

    /// @notice Rehearse the DECREASE_LIQUIDITY and the BURN_POSITION exit on the PositionManager path (one rehearser).
    function rehearseBoth(RehearseParams calldata p)
        external
        nonReentrant
        returns (ExitReport memory decrease, ExitReport memory burn)
    {
        Rehearser r = Rehearser(payable(Clones.clone(rehearserImpl)));
        decrease = r.rehearse(p, Path.POSITION_MANAGER, ExitPath.DECREASE);
        burn = r.rehearse(p, Path.POSITION_MANAGER, ExitPath.BURN);
    }

    /// @notice Verdict for a report at a caller-chosen haircut tolerance (bps beyond `ROUNDING_WEI`).
    function classify(ExitReport memory r, uint256 toleranceBps) external pure returns (Verdict) {
        return _classify(r, toleranceBps);
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert OnlyPoolManager();
        if (!_isRehearsing()) revert NotSimulating();
        _rehearsalCallback(data);
        // _rehearsalCallback always reverts with the report
    }
}
