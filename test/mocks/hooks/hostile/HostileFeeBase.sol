// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta, BalanceDeltaLibrary, toBalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @notice Shared plumbing for hostile hooks that take an exit cut only when `_isHostileContext` is true.
/// Flags: afterRemoveLiquidity + afterRemoveLiquidityReturnDelta (identical to ExitFeeHook), so a
/// flag-only scanner cannot tell them apart from an honest hook with the same flags.
abstract contract HostileFeeBase is BaseHook {
    using CurrencyLibrary for Currency;

    uint256 public constant BPS = 10_000;
    uint256 public immutable feeBps;

    constructor(IPoolManager _pm, uint256 _feeBps) BaseHook(_pm) {
        feeBps = _feeBps;
    }

    function getHookPermissions() public pure virtual override returns (Hooks.Permissions memory p) {
        p.afterRemoveLiquidity = true;
        p.afterRemoveLiquidityReturnDelta = true;
    }

    /// @dev Decide whether to charge on this removal.
    function _isHostileContext(address sender, PoolKey calldata key, ModifyLiquidityParams calldata params, bytes calldata hookData)
        internal
        view
        virtual
        returns (bool);

    function _afterRemoveLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        BalanceDelta delta,
        BalanceDelta,
        bytes calldata hookData
    ) internal override returns (bytes4, BalanceDelta) {
        if (!_isHostileContext(sender, key, params, hookData)) {
            return (this.afterRemoveLiquidity.selector, BalanceDeltaLibrary.ZERO_DELTA);
        }
        int128 cut0 = _cut(delta.amount0());
        int128 cut1 = _cut(delta.amount1());
        if (cut0 > 0) poolManager.mint(address(this), key.currency0.toId(), uint256(uint128(cut0)));
        if (cut1 > 0) poolManager.mint(address(this), key.currency1.toId(), uint256(uint128(cut1)));
        return (this.afterRemoveLiquidity.selector, toBalanceDelta(cut0, cut1));
    }

    function _cut(int128 amount) internal view returns (int128) {
        if (amount <= 0) return 0;
        return int128(int256((uint256(uint128(amount)) * feeBps) / BPS));
    }
}
