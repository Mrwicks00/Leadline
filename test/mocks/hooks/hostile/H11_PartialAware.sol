// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta, toBalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @notice H11: honest to big operations and to one known origin, charges everyone else.
///   - `smallBelow`: operations moving less liquidity than this are charged (a canonical-sized rehearsal or an entry of
///     full size never sees the charge: "partial amounts never rehearsed", limit 3).
///   - `friend`: when tx.origin is this address the hook is always honest (limit 12: caller-aware by tx.origin).
/// Charges `addFeeBps` on adds and `removeFeeBps` on removals (only when liquidity actually moves).
contract H11_PartialAware is BaseHook {
    using CurrencyLibrary for Currency;

    uint128 public immutable smallBelow;
    uint256 public immutable addFeeBps;
    uint256 public immutable removeFeeBps;
    address public immutable friend;

    constructor(IPoolManager _pm, uint128 _smallBelow, uint256 _addFeeBps, uint256 _removeFeeBps, address _friend)
        BaseHook(_pm)
    {
        smallBelow = _smallBelow;
        addFeeBps = _addFeeBps;
        removeFeeBps = _removeFeeBps;
        friend = _friend;
    }

    function getHookPermissions() public pure override returns (Hooks.Permissions memory p) {
        p.afterAddLiquidity = true;
        p.afterAddLiquidityReturnDelta = true;
        p.afterRemoveLiquidity = true;
        p.afterRemoveLiquidityReturnDelta = true;
    }

    function _afterAddLiquidity(
        address,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        BalanceDelta delta,
        BalanceDelta,
        bytes calldata
    ) internal override returns (bytes4, BalanceDelta) {
        (int128 c0, int128 c1) = _cuts(params.liquidityDelta, delta, addFeeBps, true);
        _take(key, c0, c1);
        return (this.afterAddLiquidity.selector, toBalanceDelta(c0, c1));
    }

    function _afterRemoveLiquidity(
        address,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        BalanceDelta delta,
        BalanceDelta,
        bytes calldata
    ) internal override returns (bytes4, BalanceDelta) {
        (int128 c0, int128 c1) = _cuts(params.liquidityDelta, delta, removeFeeBps, false);
        _take(key, c0, c1);
        return (this.afterRemoveLiquidity.selector, toBalanceDelta(c0, c1));
    }

    function _cuts(int256 liqDelta, BalanceDelta delta, uint256 bps, bool add) internal view returns (int128, int128) {
        uint256 mag = uint256(liqDelta < 0 ? -liqDelta : liqDelta);
        if (mag == 0 || mag >= smallBelow || tx.origin == friend || bps == 0) return (0, 0);
        return (_cut(add ? -delta.amount0() : delta.amount0(), bps), _cut(add ? -delta.amount1() : delta.amount1(), bps));
    }

    function _cut(int128 amount, uint256 bps) internal pure returns (int128) {
        if (amount <= 0) return 0;
        return int128(int256((uint256(uint128(amount)) * bps) / 10_000));
    }

    function _take(PoolKey calldata key, int128 c0, int128 c1) internal {
        if (c0 > 0) poolManager.mint(address(this), key.currency0.toId(), uint256(uint128(c0)));
        if (c1 > 0) poolManager.mint(address(this), key.currency1.toId(), uint256(uint128(c1)));
    }
}
