// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta, BalanceDeltaLibrary, toBalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @notice H8: charges `feeBps` on exit, but only for positions older than `minAge` blocks. A fresh add-then-remove
/// (what an entry rehearsal does) is always honest; a real aged position is not. Records the add block per position salt.
contract H8_AgeGated is BaseHook {
    using CurrencyLibrary for Currency;

    uint256 public immutable feeBps;
    uint256 public immutable minAge;
    mapping(bytes32 salt => uint256 blockNumber) public bornAt;

    constructor(IPoolManager _pm, uint256 _feeBps, uint256 _minAge) BaseHook(_pm) {
        feeBps = _feeBps;
        minAge = _minAge;
    }

    function getHookPermissions() public pure override returns (Hooks.Permissions memory p) {
        p.beforeAddLiquidity = true;
        p.afterRemoveLiquidity = true;
        p.afterRemoveLiquidityReturnDelta = true;
    }

    function _beforeAddLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata params, bytes calldata)
        internal
        override
        returns (bytes4)
    {
        if (bornAt[params.salt] == 0) bornAt[params.salt] = block.number;
        return this.beforeAddLiquidity.selector;
    }

    function _afterRemoveLiquidity(
        address,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        BalanceDelta delta,
        BalanceDelta,
        bytes calldata
    ) internal override returns (bytes4, BalanceDelta) {
        uint256 born = bornAt[params.salt];
        if (born == 0 || block.number - born < minAge) {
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
        return int128(int256((uint256(uint128(amount)) * feeBps) / 10_000));
    }
}
