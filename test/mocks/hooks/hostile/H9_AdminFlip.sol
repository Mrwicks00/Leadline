// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta, BalanceDeltaLibrary, toBalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @notice H9: an honest hook with an owner who can switch on an exit fee at any time (no proxy, no delegatecall).
/// Starts at 0 bps, so every entry rehearsal passes. The owner flips it after money is in.
contract H9_AdminFlip is BaseHook {
    using CurrencyLibrary for Currency;

    address public owner;
    uint256 public feeBps;

    constructor(IPoolManager _pm, address _owner) BaseHook(_pm) {
        owner = _owner;
    }

    function setFee(uint256 bps) external {
        require(msg.sender == owner, "owner");
        feeBps = bps;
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
        if (feeBps == 0) return (this.afterRemoveLiquidity.selector, BalanceDeltaLibrary.ZERO_DELTA);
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
