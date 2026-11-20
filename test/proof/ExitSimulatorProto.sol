// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {IERC6909Claims} from "@uniswap/v4-core/src/interfaces/external/IERC6909Claims.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TransientStateLibrary} from "@uniswap/v4-core/src/libraries/TransientStateLibrary.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";

/// @title ExitSimulatorProto (task 3 prototype)
/// @notice Rehearses a real deposit and a real withdrawal against a hooked v4 pool, measures what the
/// caller gets back, then REVERTS so nothing persists. Two paths:
///   POSITION_MANAGER (primary): the PoolManager is unlocked by this contract, and the add/remove are
///     PositionManager actions run through `modifyLiquiditiesWithoutUnlock`. The hook sees
///     sender = PositionManager (as for real users) and IMsgSender(sender).msgSender() = this contract.
///   DIRECT (secondary): this contract calls PoolManager.modifyLiquidity itself, sender = this contract.
/// No funds are needed: add and remove net inside one unlock and the unlock reverts before settlement.
contract ExitSimulatorProto is IUnlockCallback {
    using TransientStateLibrary for IPoolManager;
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;
    using CurrencyLibrary for Currency;

    // ---------------------------------------------------------------- types
    enum Path {
        DIRECT,
        POSITION_MANAGER
    }

    enum Verdict {
        PASS,
        BLOCK_FEE, // exit pays out less than the deposit cost beyond rounding
        BLOCK_LOCK, // remove reverted
        BLOCK_ADD, // add reverted: cannot deposit at all
        BLOCK_FAILED // out of gas / unclassifiable failure; treated as blocked, never as PASS
    }

    struct Params {
        PoolKey key;
        int24 tickLower;
        int24 tickUpper;
        uint128 liquidity;
        bytes hookData;
    }

    struct Report {
        Verdict verdict;
        Path path;
        uint256 added0; // what the deposit cost (caller delta, magnitude)
        uint256 added1;
        uint256 returned0; // what the withdrawal paid
        uint256 returned1;
        uint256 haircut0; // added - returned, floored at 0
        uint256 haircut1;
        uint256 haircutBps; // max over both tokens
        int256 hookClaims0; // change in the hook's ERC6909 claims during the rehearsal
        int256 hookClaims1;
        bool addReverted;
        bool removeReverted;
        bytes4 addRevertSelector; // inner selector, unwrapped from the PoolManager's WrappedError
        bytes4 removeRevertSelector;
        bool outOfGas; // a phase consumed (almost) its whole gas cap
        bool returndataTruncated; // a hook returned more data than we are willing to copy
        bool priceMoved; // slot0 sqrtPrice differs before add and after remove
        uint256 gasUsedAdd;
        uint256 gasUsedRemove;
        uint256 tokenId; // PositionManager path only
        uint64 blockNumber;
        bytes32 hookCodeHash;
    }

    // ---------------------------------------------------------------- errors
    error OnlyPoolManager();
    error Reentrancy();
    error NotSimulating();
    error InsufficientGas(uint256 have, uint256 need);
    error SimulationDidNotRevert();
    error MalformedReport();
    error ZeroLiquidity();
    /// @dev The one and only way a rehearsal ends: unwinds the unlock, carrying the report.
    error Reported(Report report);

    // ---------------------------------------------------------------- config
    uint256 public constant ROUNDING_WEI = 2; // add rounds up, remove rounds down
    uint256 public constant TOLERANCE_BPS = 1; // 0.01% beyond rounding is still PASS
    uint256 internal constant MAX_RETURN = 2048; // bounded returndata copy
    // A hook that burns all gas only consumes ~95% of the phase cap: each hop (simulator -> PositionManager ->
    // PoolManager -> hook) keeps 1/64. So anything >= 90% of the cap is classed as gas exhaustion.
    uint256 internal constant OOG_PCT = 90;
    uint256 internal constant PHASE_OVERHEAD_GAS = 150_000; // callback bookkeeping + reverting with the report
    bytes32 internal constant GUARD_SLOT = keccak256("leadline.simulator.guard");

    IPoolManager public immutable poolManager;
    IPositionManager public immutable positionManager;
    /// @notice Gas cap applied to each phase (add, remove). Hooks can't be capped individually (v4 forwards all
    /// gas to them) so the cap is on the PositionManager / PoolManager call that contains the hook call.
    uint256 public immutable maxGasPerPhase;

    constructor(IPoolManager _pm, IPositionManager _posm, uint256 _maxGasPerPhase) {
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

    // ---------------------------------------------------------------- entry point
    /// @notice Rehearse deposit + withdrawal of `p.liquidity` on `p.key`. Never changes persistent state.
    function simulate(Params calldata p, Path path) external nonReentrant returns (Report memory r) {
        if (p.liquidity == 0) revert ZeroLiquidity();
        // Fail loudly rather than give a false BLOCK because the caller supplied too little gas.
        uint256 need = ((2 * maxGasPerPhase + 2 * PHASE_OVERHEAD_GAS) * 64) / 63 + 100_000;
        if (gasleft() < need) revert InsufficientGas(gasleft(), need);

        bytes memory callData = abi.encodeCall(IPoolManager.unlock, (abi.encode(p, path)));
        (bool ok, bytes memory ret,,) =
            _boundedCall(address(poolManager), callData, 2 * maxGasPerPhase + 2 * PHASE_OVERHEAD_GAS);

        if (ok) revert SimulationDidNotRevert();
        if (ret.length < 4 || bytes4(ret) != Reported.selector) {
            // Failure outside our phase handling (e.g. the whole unlock ran out of gas). Report it as blocked.
            r.verdict = Verdict.BLOCK_FAILED;
            r.path = path;
            r.outOfGas = true;
            r.blockNumber = uint64(block.number);
            r.hookCodeHash = address(p.key.hooks).codehash;
            return r;
        }
        assembly ("memory-safe") {
            // strip the 4-byte selector so abi.decode sees the struct
            ret := add(ret, 4)
            mstore(ret, sub(mload(ret), 4))
        }
        if (ret.length < 32 * 8) revert MalformedReport();
        r = abi.decode(ret, (Report));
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

        (Params memory p, Path path) = abi.decode(data, (Params, Path));
        Report memory r;
        r.path = path;
        r.blockNumber = uint64(block.number);
        r.hookCodeHash = address(p.key.hooks).codehash;
        _run(p, path, r);
        return _finish(r);
    }

    function _run(Params memory p, Path path, Report memory r) private {
        (uint160 priceBefore,,,) = poolManager.getSlot0(p.key.toId());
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
        if (!_remove(p, path, r)) return;
        // credit paid out by the remove = net delta after remove minus delta after add
        int256 ret0 = poolManager.currencyDelta(payer, p.key.currency0) - add0;
        int256 ret1 = poolManager.currencyDelta(payer, p.key.currency1) - add1;
        r.returned0 = ret0 > 0 ? uint256(ret0) : 0;
        r.returned1 = ret1 > 0 ? uint256(ret1) : 0;
        r.hookClaims0 = _claims(address(p.key.hooks), p.key.currency0) - claims0Before;
        r.hookClaims1 = _claims(address(p.key.hooks), p.key.currency1) - claims1Before;
        (uint160 priceAfter,,,) = poolManager.getSlot0(p.key.toId());
        r.priceMoved = priceAfter != priceBefore;

        r.haircut0 = r.added0 > r.returned0 ? r.added0 - r.returned0 : 0;
        r.haircut1 = r.added1 > r.returned1 ? r.added1 - r.returned1 : 0;
        uint256 bps0 = r.added0 == 0 ? 0 : (r.haircut0 * 10_000) / r.added0;
        uint256 bps1 = r.added1 == 0 ? 0 : (r.haircut1 * 10_000) / r.added1;
        r.haircutBps = bps0 > bps1 ? bps0 : bps1;
    }

    function _add(Params memory p, Path path, Report memory r) private returns (bool) {
        (bool ok, bytes memory ret, bool trunc, uint256 gasUsed) = _addPhase(p, path);
        r.gasUsedAdd = gasUsed;
        if (!ok) _markFailure(r, true, ret, trunc, gasUsed);
        return ok;
    }

    function _remove(Params memory p, Path path, Report memory r) private returns (bool) {
        (bool ok, bytes memory ret, bool trunc, uint256 gasUsed) = _removePhase(p, path, r.tokenId);
        r.gasUsedRemove = gasUsed;
        if (!ok) _markFailure(r, false, ret, trunc, gasUsed);
        return ok;
    }

    // ---------------------------------------------------------------- phases
    function _addPhase(Params memory p, Path path)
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
                (p.key, ModifyLiquidityParams(p.tickLower, p.tickUpper, int256(uint256(p.liquidity)), bytes32(0)), p.hookData)
            ),
            maxGasPerPhase
        );
    }

    function _removePhase(Params memory p, Path path, uint256 tokenId)
        private
        returns (bool ok, bytes memory ret, bool trunc, uint256 gasUsed)
    {
        if (path == Path.POSITION_MANAGER) {
            bytes memory actions = abi.encodePacked(uint8(Actions.DECREASE_LIQUIDITY));
            bytes[] memory params = new bytes[](1);
            params[0] = abi.encode(tokenId, uint256(p.liquidity), uint128(0), uint128(0), p.hookData);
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
                (p.key, ModifyLiquidityParams(p.tickLower, p.tickUpper, -int256(uint256(p.liquidity)), bytes32(0)), p.hookData)
            ),
            maxGasPerPhase
        );
    }

    // ---------------------------------------------------------------- helpers
    function _markFailure(Report memory r, bool isAdd, bytes memory ret, bool trunc, uint256 gasUsed) private view {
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

    /// @dev Reverts with the report. Verdict is computed here so every exit path classifies identically.
    function _finish(Report memory r) private pure returns (bytes memory) {
        if (r.outOfGas || r.returndataTruncated) {
            r.verdict = Verdict.BLOCK_FAILED;
        } else if (r.addReverted) {
            r.verdict = Verdict.BLOCK_ADD;
        } else if (r.removeReverted) {
            r.verdict = Verdict.BLOCK_LOCK;
        } else if (_exceeds(r.added0, r.haircut0) || _exceeds(r.added1, r.haircut1)) {
            r.verdict = Verdict.BLOCK_FEE;
        } else {
            r.verdict = Verdict.PASS;
        }
        revert Reported(r);
    }

    function _exceeds(uint256 added, uint256 haircut) private pure returns (bool) {
        uint256 tol = (added * TOLERANCE_BPS) / 10_000;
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
