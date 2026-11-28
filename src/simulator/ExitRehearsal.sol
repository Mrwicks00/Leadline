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
import {ExitMath} from "./ExitMath.sol";

/// @dev Transient slot that marks "an unlock in progress is a rehearsal". Shared by the engine and by whoever routes
/// `unlockCallback` to it (the vault reads it directly).
bytes32 constant REHEARSING_SLOT = keccak256("leadline.rehearsal.active");

/// @title ExitRehearsal
/// @notice The rehearsal engine (shared by ExitSimulator and the vault). Rehearses a real deposit and a real
/// withdrawal against a hooked v4 pool, measures what comes back, then REVERTS so nothing persists.
///  Path.POSITION_MANAGER (primary): the inheriting contract unlocks the PoolManager, and the add/remove are
///    PositionManager actions run through `modifyLiquiditiesWithoutUnlock`. The hook sees sender = PositionManager
///    (as for real users) and IMsgSender(sender).msgSender() = the inheriting contract. When the inheriting contract
///    is the vault, that is the same actor as the vault's real move.
///  Path.DIRECT (secondary): the inheriting contract calls PoolManager.modifyLiquidity itself.
///  ExitPath.DECREASE / ExitPath.BURN: the withdrawal action rehearsed (BURN needs the PositionManager path).
/// No funds are needed: add and remove net inside one unlock and the unlock reverts before settlement.
/// Inheriting contracts must route `unlockCallback` to `_rehearsalCallback` while `_isRehearsing()`.
abstract contract ExitRehearsal {
    using TransientStateLibrary for IPoolManager;
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;
    using CurrencyLibrary for Currency;

    // ---------------------------------------------------------------- errors
    error InsufficientGas(uint256 have, uint256 need);
    error SimulationDidNotRevert();
    error MalformedReport();
    error ZeroLiquidity();
    error NoExitMath();
    /// @dev BURN_POSITION only exists on the PositionManager path.
    error BurnNeedsPositionManager();
    /// @dev The one and only way a rehearsal ends: unwinds the unlock, carrying the report.
    error Reported(ExitReport report);

    // ---------------------------------------------------------------- config
    uint256 public constant ROUNDING_WEI = 2; // add rounds up, remove rounds down
    uint256 public constant DEFAULT_TOLERANCE_BPS = 1; // 0.01% beyond rounding is still PASS
    uint256 public constant BPS = 10_000;
    uint256 internal constant MAX_RETURN = 2048; // bounded returndata copy
    // A hook that burns all gas only consumes ~95% of the phase cap: each hop (rehearser -> PositionManager ->
    // PoolManager -> hook) keeps 1/64. So anything >= 90% of the cap is classed as gas exhaustion.
    uint256 internal constant OOG_PCT = 90;
    uint256 internal constant PHASE_OVERHEAD_GAS = 150_000; // callback bookkeeping + reverting with the report
    /// @dev Number of 32-byte words in ExitReport (all fields are static). Guarded by a unit test.
    uint256 internal constant REPORT_WORDS = 26;
    uint8 internal constant MODE_REHEARSE = 0; // new deposit + exit
    uint8 internal constant MODE_PROBE = 1; // exit of an existing position

    /// @notice Gas cap applied to each phase (add, remove). v4 forwards all gas to hooks, so the cap is on the
    /// PositionManager / PoolManager call that contains the hook call.
    uint256 public immutable maxGasPerPhase;

    /// @notice Pure maths helper for probes (address(0) = probes unavailable, e.g. the public simulator).
    ExitMath public immutable exitMath;

    constructor(uint256 _maxGasPerPhase, ExitMath _exitMath) {
        maxGasPerPhase = _maxGasPerPhase;
        exitMath = _exitMath;
    }

    function _pm() internal view virtual returns (IPoolManager);

    function _posm() internal view virtual returns (IPositionManager);

    // ---------------------------------------------------------------- rehearsal driver
    /// @dev Rehearse a NEW deposit of `p.liquidity` and its exit, then revert.
    function _rehearse(RehearseParams memory p, Path path, ExitPath exitPath) internal returns (ExitReport memory) {
        if (p.liquidity == 0) revert ZeroLiquidity();
        if (path == Path.DIRECT && exitPath == ExitPath.BURN) revert BurnNeedsPositionManager();
        return _execute(abi.encode(uint8(MODE_REHEARSE), abi.encode(p, path, exitPath)), p, path, exitPath);
    }

    /// @dev Probe an EXISTING position: rehearse removing `p.liquidity` from `tokenId` (owned by the rehearser) with
    /// the position's real age and the real tokenId, then revert. `report.added0/1` hold the REFERENCE amounts (what a
    /// fair exit returns at the current price), `returned0/1` what the exit really paid; the haircut is the
    /// difference. Catches hooks whose behaviour depends on the age of the position or on settings changed since entry.
    function _probe(RehearseParams memory p, uint256 tokenId) internal returns (ExitReport memory) {
        if (p.liquidity == 0) revert ZeroLiquidity();
        return _execute(abi.encode(uint8(MODE_PROBE), abi.encode(p, tokenId)), p, Path.POSITION_MANAGER, ExitPath.DECREASE);
    }

    function _execute(bytes memory unlockData, RehearseParams memory p, Path path, ExitPath exitPath)
        private
        returns (ExitReport memory r)
    {
        // Fail loudly rather than give a false BLOCK because the caller supplied too little gas.
        uint256 budget = 2 * maxGasPerPhase + 2 * PHASE_OVERHEAD_GAS;
        uint256 need = (budget * 64) / 63 + 100_000;
        if (gasleft() < need) revert InsufficientGas(gasleft(), need);

        bytes memory callData = abi.encodeCall(IPoolManager.unlock, (unlockData));
        _setRehearsing(true);
        (bool ok, bytes memory ret,,) = _boundedCall(address(_pm()), callData, budget);
        _setRehearsing(false);

        if (ok) revert SimulationDidNotRevert();
        if (ret.length < 4 || bytes4(ret) != Reported.selector) {
            // Failure outside the phase handling (e.g. the whole unlock ran out of gas): blocked, not PASS.
            _initReport(r, p, path, exitPath);
            r.outOfGas = true;
            r.verdict = Verdict.BLOCK_FAILED;
            return r;
        }
        // The report is 26 static words; memory layout == ABI layout, so it is copied word by word (no ABI coder).
        if (ret.length != 4 + REPORT_WORDS * 32) revert MalformedReport();
        assembly ("memory-safe") {
            let src := add(ret, 0x24) // skip the length word and the 4-byte error selector
            for { let i := 0 } lt(i, REPORT_WORDS) { i := add(i, 1) } {
                mstore(add(r, mul(i, 0x20)), mload(add(src, mul(i, 0x20))))
            }
        }
    }

    function _initReport(ExitReport memory r, RehearseParams memory p, Path path, ExitPath exitPath) private view {
        r.path = path;
        r.exitPath = exitPath;
        r.poolId = p.key.toId();
        r.hook = address(p.key.hooks);
        r.blockNumber = uint64(block.number);
        r.hookCodeHash = address(p.key.hooks).codehash;
    }

    // ---------------------------------------------------------------- rehearsal callback
    /// @dev Call from `unlockCallback` when `_isRehearsing()`. Never returns: always reverts with `Reported`.
    function _rehearsalCallback(bytes calldata data) internal {
        (uint8 mode, bytes memory inner) = abi.decode(data, (uint8, bytes));
        ExitReport memory r;
        if (mode == MODE_REHEARSE) {
            (RehearseParams memory p, Path path, ExitPath exitPath) = abi.decode(inner, (RehearseParams, Path, ExitPath));
            _initReport(r, p, path, exitPath);
            _run(p, path, exitPath, r);
        } else {
            (RehearseParams memory p, uint256 tokenId) = abi.decode(inner, (RehearseParams, uint256));
            _initReport(r, p, Path.POSITION_MANAGER, ExitPath.DECREASE);
            _probeRun(p, tokenId, r);
        }
        r.verdict = _classify(r, DEFAULT_TOLERANCE_BPS);
        _revertWithReport(r);
    }

    /// @dev revert Reported(r) without the ABI coder: selector, then the 26 words of the struct.
    function _revertWithReport(ExitReport memory r) private pure {
        bytes4 sel = Reported.selector;
        assembly ("memory-safe") {
            let ptr := mload(0x40)
            mstore(ptr, sel)
            for { let i := 0 } lt(i, REPORT_WORDS) { i := add(i, 1) } {
                mstore(add(add(ptr, 4), mul(i, 0x20)), mload(add(r, mul(i, 0x20))))
            }
            revert(ptr, add(4, mul(REPORT_WORDS, 0x20)))
        }
    }

    function _setRehearsing(bool on) private {
        bytes32 slot = REHEARSING_SLOT;
        assembly {
            tstore(slot, on)
        }
    }

    function _isRehearsing() internal view returns (bool on) {
        bytes32 slot = REHEARSING_SLOT;
        assembly {
            on := tload(slot)
        }
    }

    /// @notice Verdict for a report at a caller-chosen haircut tolerance (bps beyond `ROUNDING_WEI`).
    function _classify(ExitReport memory r, uint256 toleranceBps) internal pure returns (Verdict) {
        if (r.outOfGas || r.returndataTruncated) return Verdict.BLOCK_FAILED;
        if (r.addReverted) return Verdict.BLOCK_ADD;
        if (r.removeReverted) return Verdict.BLOCK_LOCK;
        if (_exceeds(r.added0, r.haircut0, toleranceBps) || _exceeds(r.added1, r.haircut1, toleranceBps)) {
            return Verdict.BLOCK_FEE;
        }
        return Verdict.PASS;
    }

    /// @dev What was measured before the exit, to compare against after it.
    struct Snap {
        uint160 price;
        int256 claims0;
        int256 claims1;
        int256 add0; // PositionManager / rehearser delta after the add (0 for a probe)
        int256 add1;
        address payer;
    }

    /// @dev Called inside the rehearsal's unlock, before the add. Default: nothing (the vault is funded by being the
    /// vault). The public one-off rehearser overrides it to borrow tokens from the PoolManager (reverted with the rest).
    function _fund(RehearseParams memory p) internal virtual {}

    function _snapClaims(RehearseParams memory p, Snap memory sn) internal view virtual {
        sn.claims0 = _claims(address(p.key.hooks), p.key.currency0);
        sn.claims1 = _claims(address(p.key.hooks), p.key.currency1);
    }

    function _snap(RehearseParams memory p, address payer) private view returns (Snap memory sn) {
        (sn.price,,,) = _pm().getSlot0(p.key.toId());
        _snapClaims(p, sn);
        sn.payer = payer;
    }

    function _run(RehearseParams memory p, Path path, ExitPath exitPath, ExitReport memory r) private {
        // The account whose delta the PoolManager tracks: PositionManager on the PM path, us on the direct path.
        Snap memory sn = _snap(p, path == Path.POSITION_MANAGER ? address(_posm()) : address(this));
        // The borrow would sit in the direct path's own measured delta, so only the PositionManager path is funded.
        if (path == Path.POSITION_MANAGER) _fund(p);

        // ---- add
        if (!_add(p, path, r)) return;
        if (path == Path.POSITION_MANAGER) r.tokenId = _posm().nextTokenId() - 1; // MINT bumped the counter
        sn.add0 = _pm().currencyDelta(sn.payer, p.key.currency0);
        sn.add1 = _pm().currencyDelta(sn.payer, p.key.currency1);
        r.added0 = sn.add0 < 0 ? uint256(-sn.add0) : 0;
        r.added1 = sn.add1 < 0 ? uint256(-sn.add1) : 0;

        // ---- remove
        if (!_remove(p, path, exitPath, r)) return;
        _measure(p, sn, r);
    }

    function _probeRun(RehearseParams memory p, uint256 tokenId, ExitReport memory r) private {
        Snap memory sn = _snap(p, address(_posm()));
        _fund(p);
        (, int24 tick,,) = _pm().getSlot0(r.poolId);
        if (address(exitMath) == address(0)) revert NoExitMath();
        (r.added0, r.added1) = exitMath.referenceAmounts(sn.price, tick, p.tickLower, p.tickUpper, p.liquidity);
        r.tokenId = tokenId;
        if (!_remove(p, Path.POSITION_MANAGER, ExitPath.DECREASE, r)) return;
        _measure(p, sn, r);
    }

    /// @dev After a successful exit: what it paid, the hook's cut, whether the price moved, the haircut.
    function _measure(RehearseParams memory p, Snap memory sn, ExitReport memory r) private view {
        // credit paid out by the remove = net delta after remove minus delta after add
        int256 ret0 = _pm().currencyDelta(sn.payer, p.key.currency0) - sn.add0;
        int256 ret1 = _pm().currencyDelta(sn.payer, p.key.currency1) - sn.add1;
        r.returned0 = ret0 > 0 ? uint256(ret0) : 0;
        r.returned1 = ret1 > 0 ? uint256(ret1) : 0;
        _extras(p, sn, r);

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
                address(_posm()),
                abi.encodeCall(IPositionManager.modifyLiquiditiesWithoutUnlock, (actions, params)),
                maxGasPerPhase
            );
        }
        return _directModify(p, int256(uint256(p.liquidity)));
    }

    function _removePhase(RehearseParams memory p, Path path, ExitPath exitPath, uint256 tokenId)
        private
        returns (bool ok, bytes memory ret, bool trunc, uint256 gasUsed)
    {
        if (path == Path.POSITION_MANAGER) {
            bytes memory actions;
            bytes[] memory params = new bytes[](1);
            if (exitPath == ExitPath.BURN) {
                (actions, params[0]) = _burnCall(tokenId, p.hookData);
            } else {
                actions = abi.encodePacked(uint8(Actions.DECREASE_LIQUIDITY));
                params[0] = abi.encode(tokenId, uint256(p.liquidity), uint128(0), uint128(0), p.hookData);
            }
            return _boundedCall(
                address(_posm()),
                abi.encodeCall(IPositionManager.modifyLiquiditiesWithoutUnlock, (actions, params)),
                maxGasPerPhase
            );
        }
        return _directModify(p, -int256(uint256(p.liquidity)));
    }

    /// @dev Direct-PoolManager phase (Path.DIRECT). Virtual so a rehearser that only ever uses the PositionManager
    /// path (the vault) can drop this code.
    function _directModify(RehearseParams memory p, int256 liquidityDelta)
        internal
        virtual
        returns (bool ok, bytes memory ret, bool trunc, uint256 gasUsed)
    {
        return _boundedCall(
            address(_pm()),
            abi.encodeCall(
                IPoolManager.modifyLiquidity,
                (p.key, ModifyLiquidityParams(p.tickLower, p.tickUpper, liquidityDelta, bytes32(0)), p.hookData)
            ),
            maxGasPerPhase
        );
    }

    /// @dev BURN_POSITION action + params. Virtual so a rehearser that never burns (the vault) can drop the code.
    function _burnCall(uint256 tokenId, bytes memory hookData)
        internal
        virtual
        returns (bytes memory actions, bytes memory param)
    {
        actions = abi.encodePacked(uint8(Actions.BURN_POSITION));
        param = abi.encode(tokenId, uint128(0), uint128(0), hookData);
    }

    /// @dev Extra measurements the public reports carry (hook claims, price move). Virtual: the vault only needs the
    /// verdict inputs and skips them.
    function _extras(RehearseParams memory p, Snap memory sn, ExitReport memory r) internal view virtual {
        r.hookClaims0 = _claims(address(p.key.hooks), p.key.currency0) - sn.claims0;
        r.hookClaims1 = _claims(address(p.key.hooks), p.key.currency1) - sn.claims1;
        (uint160 priceAfter,,,) = _pm().getSlot0(r.poolId);
        r.priceMoved = priceAfter != sn.price;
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

    function _exceeds(uint256 added, uint256 haircut, uint256 toleranceBps) internal pure returns (bool) {
        uint256 tol = (added * toleranceBps) / BPS;
        if (tol < ROUNDING_WEI) tol = ROUNDING_WEI;
        return haircut > tol;
    }

    function _claims(address hook, Currency c) private view returns (int256) {
        return int256(IERC6909Claims(address(_pm())).balanceOf(hook, c.toId()));
    }

    /// @dev Unwraps v4's WrappedError(address target, bytes4 selector, bytes reason, bytes details) to the hook's
    /// own error selector; for any other revert returns the first 4 bytes.
    /// Layout (after the 4-byte error selector): [0x00] address, [0x20] hook fn selector, [0x40] offset(reason),
    /// [0x60] offset(details), [0x80] reason.length, [0xa0] reason bytes.
    function _innerSelector(bytes memory ret) internal pure virtual returns (bytes4 sel) {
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
