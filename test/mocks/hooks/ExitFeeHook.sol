// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta, toBalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @notice Takes `feeBps` of everything a liquidity provider receives on removal, via
/// afterRemoveLiquidityReturnDelta. The cut is converted to ERC6909 claims owned by the hook.
contract ExitFeeHook is BaseHook {
    using CurrencyLibrary for Currency;

    uint256 public constant BPS = 10_000;
    uint256 public immutable feeBps;

    constructor(IPoolManager _pm, uint256 _feeBps) BaseHook(_pm) {
        require(_feeBps <= BPS, "bps");
        feeBps = _feeBps;
    }

    function getHookPermissions() public pure override returns (Hooks.Permissions memory p) {
        p.afterRemoveLiquidity = true;
        p.afterRemoveLiquidityReturnDelta = true;
    }

    function _afterRemoveLiquidity(
        address,
        PoolKey calldata key,
        ModifyLiquidityParams calldata,
        BalanceDelta delta,
        BalanceDelta,
        bytes calldata
    ) internal override returns (bytes4, BalanceDelta) {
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
