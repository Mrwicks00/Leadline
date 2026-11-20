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

import {ExitReport, Verdict, Path, ExitPath} from "../types/ExitReport.sol";

/// @title ExitSimulator
/// @notice Rehearses a real deposit and a real withdrawal against a hooked v4 pool, measures what the
/// caller gets back, then REVERTS so nothing persists.
///  Path.POSITION_MANAGER (primary): this contract unlocks the PoolManager, and the add/remove are PositionManager
///    actions run through `modifyLiquiditiesWithoutUnlock`. The hook sees sender = PositionManager (as for real
///    users) and IMsgSender(sender).msgSender() = this contract.
///  Path.DIRECT (secondary): this contract calls PoolManager.modifyLiquidity itself, sender = this contract.
///  ExitPath.DECREASE / ExitPath.BURN: the withdrawal action rehearsed (BURN needs the PositionManager path).
/// No funds are needed: add and remove net inside one unlock and the unlock reverts before settlement.
/// A rehearsal is a statement about NOW, for THIS actor (docs/THREAT_MODEL.md).
contract ExitSimulator is IUnlockCallback {
    using TransientStateLibrary for IPoolManager;
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;
    using CurrencyLibrary for Currency;

    struct RehearseParams {
        PoolKey key;
        int24 tickLower;
        int24 tickUpper;
        uint128 liquidity;
        bytes hookData;
    }

    // ---------------------------------------------------------------- errors
    error OnlyPoolManager();
    error Reentrancy();
    error NotSimulating();
    error InsufficientGas(uint256 have, uint256 need);
    error SimulationDidNotRevert();
    error MalformedReport();
    error ZeroLiquidity();
    error ZeroAddress();
    /// @dev BURN_POSITION only exists on the PositionManager path.
    error BurnNeedsPositionManager();
    /// @dev The one and only way a rehearsal ends: unwinds the unlock, carrying the report.
    error Reported(ExitReport report);

    // ---------------------------------------------------------------- config
    uint256 public constant ROUNDING_WEI = 2; // add rounds up, remove rounds down
    uint256 public constant DEFAULT_TOLERANCE_BPS = 1; // 0.01% beyond rounding is still PASS
    uint256 public constant BPS = 10_000;
    uint256 internal constant MAX_RETURN = 2048; // bounded returndata copy
    // A hook that burns all gas only consumes ~95% of the phase cap: each hop (simulator -> PositionManager ->
    // PoolManager -> hook) keeps 1/64. So anything >= 90% of the cap is classed as gas exhaustion.
    uint256 internal constant OOG_PCT = 90;
    uint256 internal constant PHASE_OVERHEAD_GAS = 150_000; // callback bookkeeping + reverting with the report
    bytes32 internal constant GUARD_SLOT = keccak256("leadline.simulator.guard");

    IPoolManager public immutable poolManager;
    IPositionManager public immutable positionManager;
    /// @notice Gas cap applied to each phase (add, remove). v4 forwards all gas to hooks, so the cap is on the
    /// PositionManager / PoolManager call that contains the hook call.
    uint256 public immutable maxGasPerPhase;

    constructor(IPoolManager _pm, IPositionManager _posm, uint256 _maxGasPerPhase) {
        if (address(_pm) == address(0) || address(_posm) == address(0) || _maxGasPerPhase == 0) revert ZeroAddress();
        poolManager = _pm;
        positionManager = _posm;
        maxGasPerPhase = _maxGasPerPhase;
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

    // ---------------------------------------------------------------- public API
    /// @notice Rehearse deposit + one kind of withdrawal. Never changes persistent state.
    function rehearse(RehearseParams calldata p, Path path, ExitPath exitPath)
        external
        nonReentrant
        returns (ExitReport memory)
    {
        return _rehearse(p, path, exitPath);
    }

    /// @notice Rehearse the DECREASE_LIQUIDITY and the BURN_POSITION exit on the PositionManager path.
    function rehearseBoth(RehearseParams calldata p)
        external
        nonReentrant
        returns (ExitReport memory decrease, ExitReport memory burn)
    {
        decrease = _rehearse(p, Path.POSITION_MANAGER, ExitPath.DECREASE);
        burn = _rehearse(p, Path.POSITION_MANAGER, ExitPath.BURN);
    }

    /// @notice Verdict for a report at a caller-chosen haircut tolerance (bps beyond `ROUNDING_WEI`).
    function classify(ExitReport memory r, uint256 toleranceBps) public pure returns (Verdict) {
        if (r.outOfGas || r.returndataTruncated) return Verdict.BLOCK_FAILED;
        if (r.addReverted) return Verdict.BLOCK_ADD;
        if (r.removeReverted) return Verdict.BLOCK_LOCK;
        if (_exceeds(r.added0, r.haircut0, toleranceBps) || _exceeds(r.added1, r.haircut1, toleranceBps)) {
            return Verdict.BLOCK_FEE;
        }
        return Verdict.PASS;
    }

    // ---------------------------------------------------------------- rehearsal driver
    function _rehearse(RehearseParams calldata p, Path path, ExitPath exitPath)
        private
        returns (ExitReport memory r)
    {
        if (p.liquidity == 0) revert ZeroLiquidity();
        if (path == Path.DIRECT && exitPath == ExitPath.BURN) revert BurnNeedsPositionManager();
        // Fail loudly rather than give a false BLOCK because the caller supplied too little gas.
        uint256 budget = 2 * maxGasPerPhase + 2 * PHASE_OVERHEAD_GAS;
        uint256 need = (budget * 64) / 63 + 100_000;
        if (gasleft() < need) revert InsufficientGas(gasleft(), need);

        bytes memory callData = abi.encodeCall(IPoolManager.unlock, (abi.encode(p, path, exitPath)));
        (bool ok, bytes memory ret,,) = _boundedCall(address(poolManager), callData, budget);

        if (ok) revert SimulationDidNotRevert();
        if (ret.length < 4 || bytes4(ret) != Reported.selector) {
            // Failure outside the phase handling (e.g. the whole unlock ran out of gas): blocked, not PASS.
            r.path = path;
            r.exitPath = exitPath;
            r.poolId = p.key.toId();
            r.hook = address(p.key.hooks);
            r.outOfGas = true;
            r.blockNumber = uint64(block.number);
            r.hookCodeHash = address(p.key.hooks).codehash;
            r.verdict = Verdict.BLOCK_FAILED;
            return r;
        }
        uint256 expected = abi.encode(r).length;
        assembly ("memory-safe") {
            // strip the 4-byte selector so abi.decode sees the struct
            let len := mload(ret)
            ret := add(ret, 4)
            mstore(ret, sub(len, 4))
        }
        if (ret.length != expected) revert MalformedReport();
        r = abi.decode(ret, (ExitReport));
    }

    // ---------------------------------------------------------------- unlock callback
    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert OnlyPoolManager();
        bytes32 slot = GUARD_SLOT;
        uint256 locked;
        assembly {
            locked := tload(slot)
        }
        if (locked == 0) revert NotSimulating();

        (RehearseParams memory p, Path path, ExitPath exitPath) = abi.decode(data, (RehearseParams, Path, ExitPath));
        ExitReport memory r;
        r.path = path;
        r.exitPath = exitPath;
        r.poolId = p.key.toId();
        r.hook = address(p.key.hooks);
        r.blockNumber = uint64(block.number);
        r.hookCodeHash = address(p.key.hooks).codehash;
        _run(p, path, exitPath, r);
        r.verdict = classify(r, DEFAULT_TOLERANCE_BPS);
        revert Reported(r);
    }

    function _run(RehearseParams memory p, Path path, ExitPath exitPath, ExitReport memory r) private {
        (uint160 priceBefore,,,) = poolManager.getSlot0(r.poolId);
        int256 claims0Before = _claims(address(p.key.hooks), p.key.currency0);
        int256 claims1Before = _claims(address(p.key.hooks), p.key.currency1);
        // The account whose delta the PoolManager tracks: PositionManager on the PM path, us on the direct path.
        address payer = path == Path.POSITION_MANAGER ? address(positionManager) : address(this);

        // ---- add
        if (!_add(p, path, r)) return;
        if (path == Path.POSITION_MANAGER) r.tokenId = positionManager.nextTokenId() - 1; // MINT bumped the counter
        int256 add0 = poolManager.currencyDelta(payer, p.key.currency0);
        int256 add1 = poolManager.currencyDelta(payer, p.key.currency1);
        r.added0 = add0 < 0 ? uint256(-add0) : 0;
        r.added1 = add1 < 0 ? uint256(-add1) : 0;

        // ---- remove
        if (!_remove(p, path, exitPath, r)) return;
        // credit paid out by the remove = net delta after remove minus delta after add
        int256 ret0 = poolManager.currencyDelta(payer, p.key.currency0) - add0;
        int256 ret1 = poolManager.currencyDelta(payer, p.key.currency1) - add1;
        r.returned0 = ret0 > 0 ? uint256(ret0) : 0;
        r.returned1 = ret1 > 0 ? uint256(ret1) : 0;
        r.hookClaims0 = _claims(address(p.key.hooks), p.key.currency0) - claims0Before;
        r.hookClaims1 = _claims(address(p.key.hooks), p.key.currency1) - claims1Before;
        (uint160 priceAfter,,,) = poolManager.getSlot0(r.poolId);
        r.priceMoved = priceAfter != priceBefore;

        r.haircut0 = r.added0 > r.returned0 ? r.added0 - r.returned0 : 0;
        r.haircut1 = r.added1 > r.returned1 ? r.added1 - r.returned1 : 0;
        uint256 bps0 = r.added0 == 0 ? 0 : (r.haircut0 * BPS) / r.added0;
        uint256 bps1 = r.added1 == 0 ? 0 : (r.haircut1 * BPS) / r.added1;
        r.haircutBps = bps0 > bps1 ? bps0 : bps1;
    }

    function _add(RehearseParams memory p, Path path, ExitReport memory r) private returns (bool) {
        (bool ok, bytes memory ret, bool trunc, uint256 gasUsed) = _addPhase(p, path);
        r.gasUsedAdd = gasUsed;
        if (!ok) _markFailure(r, true, ret, trunc, gasUsed);
        return ok;
    }

    function _remove(RehearseParams memory p, Path path, ExitPath exitPath, ExitReport memory r)
        private
        returns (bool)
    {
        (bool ok, bytes memory ret, bool trunc, uint256 gasUsed) = _removePhase(p, path, exitPath, r.tokenId);
        r.gasUsedRemove = gasUsed;
        if (!ok) _markFailure(r, false, ret, trunc, gasUsed);
        return ok;
    }

    // ---------------------------------------------------------------- phases
    function _addPhase(RehearseParams memory p, Path path)
        private
        returns (bool ok, bytes memory ret, bool trunc, uint256 gasUsed)
    {
        if (path == Path.POSITION_MANAGER) {
            bytes memory actions = abi.encodePacked(uint8(Actions.MINT_POSITION));
            bytes[] memory params = new bytes[](1);
            params[0] = abi.encode(
                p.key,
                p.tickLower,
                p.tickUpper,
                uint256(p.liquidity),
                type(uint128).max,
                type(uint128).max,
                address(this),
                p.hookData
            );
            return _boundedCall(
                address(positionManager),
                abi.encodeCall(IPositionManager.modifyLiquiditiesWithoutUnlock, (actions, params)),
                maxGasPerPhase
            );
        }
        return _boundedCall(
            address(poolManager),
            abi.encodeCall(
                IPoolManager.modifyLiquidity,
                (
                    p.key,
                    ModifyLiquidityParams(p.tickLower, p.tickUpper, int256(uint256(p.liquidity)), bytes32(0)),
                    p.hookData
                )
            ),
            maxGasPerPhase
        );
    }

    function _removePhase(RehearseParams memory p, Path path, ExitPath exitPath, uint256 tokenId)
        private
        returns (bool ok, bytes memory ret, bool trunc, uint256 gasUsed)
    {
        if (path == Path.POSITION_MANAGER) {
            bytes memory actions;
            bytes[] memory params = new bytes[](1);
            if (exitPath == ExitPath.BURN) {
                actions = abi.encodePacked(uint8(Actions.BURN_POSITION));
                params[0] = abi.encode(tokenId, uint128(0), uint128(0), p.hookData);
            } else {
                actions = abi.encodePacked(uint8(Actions.DECREASE_LIQUIDITY));
                params[0] = abi.encode(tokenId, uint256(p.liquidity), uint128(0), uint128(0), p.hookData);
            }
            return _boundedCall(
                address(positionManager),
                abi.encodeCall(IPositionManager.modifyLiquiditiesWithoutUnlock, (actions, params)),
                maxGasPerPhase
            );
        }
        return _boundedCall(
            address(poolManager),
            abi.encodeCall(
                IPoolManager.modifyLiquidity,
                (
                    p.key,
                    ModifyLiquidityParams(p.tickLower, p.tickUpper, -int256(uint256(p.liquidity)), bytes32(0)),
                    p.hookData
                )
            ),
            maxGasPerPhase
        );
    }

    // ---------------------------------------------------------------- helpers
    function _markFailure(ExitReport memory r, bool isAdd, bytes memory ret, bool trunc, uint256 gasUsed) private view {
        bytes4 sel = _innerSelector(ret);
        bool oog = gasUsed * 100 >= maxGasPerPhase * OOG_PCT || ret.length == 0;
        if (isAdd) {
            r.addReverted = true;
            r.addRevertSelector = sel;
        } else {
            r.removeReverted = true;
            r.removeRevertSelector = sel;
        }
        r.outOfGas = oog;
        r.returndataTruncated = trunc;
    }

    function _exceeds(uint256 added, uint256 haircut, uint256 toleranceBps) private pure returns (bool) {
        uint256 tol = (added * toleranceBps) / BPS;
        if (tol < ROUNDING_WEI) tol = ROUNDING_WEI;
        return haircut > tol;
    }

    function _claims(address hook, Currency c) private view returns (int256) {
        return int256(IERC6909Claims(address(poolManager)).balanceOf(hook, c.toId()));
    }

    /// @dev Unwraps v4's WrappedError(address target, bytes4 selector, bytes reason, bytes details) to the hook's
    /// own error selector; for any other revert returns the first 4 bytes.
    /// Layout (after the 4-byte error selector): [0x00] address, [0x20] hook fn selector, [0x40] offset(reason),
    /// [0x60] offset(details), [0x80] reason.length, [0xa0] reason bytes.
    function _innerSelector(bytes memory ret) private pure returns (bytes4 sel) {
        if (ret.length < 4) return bytes4(0);
        bytes4 outer;
        assembly ("memory-safe") {
            outer := mload(add(ret, 0x20))
        }
        if (outer != CustomRevert.WrappedError.selector) return outer;
        if (ret.length < 4 + 0xa0 + 4) return outer;
        uint256 reasonLen;
        assembly ("memory-safe") {
            reasonLen := mload(add(ret, add(0x20, add(4, 0x80))))
            sel := mload(add(ret, add(0x20, add(4, 0xa0))))
        }
        if (reasonLen < 4) return outer;
    }

    /// @dev Low-level call with an explicit gas cap and a bounded returndata copy (returndata-bomb safe).
    function _boundedCall(address target, bytes memory data, uint256 gasCap)
        private
        returns (bool ok, bytes memory ret, bool truncated, uint256 gasUsed)
    {
        uint256 g0 = gasleft();
        uint256 max = MAX_RETURN;
        assembly ("memory-safe") {
            ok := call(gasCap, target, 0, add(data, 0x20), mload(data), 0, 0)
            let size := returndatasize()
            if gt(size, max) {
                truncated := 1
                size := max
            }
            ret := mload(0x40)
            mstore(ret, size)
            returndatacopy(add(ret, 0x20), 0, size)
            mstore(0x40, add(add(ret, 0x20), and(add(size, 31), not(31))))
        }
        gasUsed = g0 - gasleft();
    }
}
