// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";

import {ExitRehearsal} from "./ExitRehearsal.sol";
import {ExitMath} from "./ExitMath.sol";
import {ExitReport, Path, ExitPath, RehearseParams} from "../types/ExitReport.sol";

/// @title RehearsalEngine
/// @notice The rehearsal engine as a stand-alone contract, built to be run by `delegatecall` from the vault so the
/// vault's runtime stays under EIP-170. Under delegatecall it runs in the VAULT's context: `address(this)` and every
/// outgoing `msg.sender` are the vault (that is the whole point: hooks see the vault, as in a real move), the transient
/// "rehearsing" flag and the unlock callback belong to the vault, and the engine's own immutables (PoolManager,
/// PositionManager, gas cap, ExitMath) are baked into this code.
///
/// TRUST: the engine runs with the vault's full authority while it executes. It is deployed by the vault's constructor
/// and its address is immutable, so it can never be swapped; but it is part of the code that must be reviewed as if it
/// were the vault itself. It holds no state of its own (no storage is declared here).
contract RehearsalEngine is ExitRehearsal {
    IPoolManager internal immutable PM;
    IPositionManager internal immutable POSM;

    constructor(IPoolManager pm_, IPositionManager posm_, uint256 maxGasPerPhase_, ExitMath exitMath_)
        ExitRehearsal(maxGasPerPhase_, exitMath_)
    {
        PM = pm_;
        POSM = posm_;
    }

    function _pm() internal view override returns (IPoolManager) {
        return PM;
    }

    function _posm() internal view override returns (IPositionManager) {
        return POSM;
    }

    /// @notice Rehearse a new deposit + its DECREASE exit (PositionManager path) as the caller. Returns only what the
    /// vault needs: the verdict (classified at `toleranceBps`), the worst haircut, and what the deposit cost.
    function rehearseV(RehearseParams calldata p, uint256 toleranceBps)
        external
        returns (uint8 verdict, uint256 haircutBps, uint256 added0, uint256 added1)
    {
        ExitReport memory r = _rehearse(p, Path.POSITION_MANAGER, ExitPath.DECREASE);
        return (uint8(_classify(r, toleranceBps)), r.haircutBps, r.added0, r.added1);
    }

    /// @notice Probe an existing position (see ExitRehearsal._probe).
    function probeV(RehearseParams calldata p, uint256 tokenId, uint256 toleranceBps)
        external
        returns (uint8 verdict, uint256 haircutBps)
    {
        ExitReport memory r = _probe(p, tokenId);
        return (uint8(_classify(r, toleranceBps)), r.haircutBps);
    }

    /// @notice The unlock callback body while rehearsing. Always reverts with the report.
    function callbackV(bytes calldata data) external {
        _rehearsalCallback(data);
    }
}
