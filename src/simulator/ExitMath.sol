// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";

/// @title ExitMath
/// @notice Pure helper used by position probes (kept out of the vault so the vault stays under EIP-170). Stateless,
/// no owner, no admin. The vault calls it with a plain staticcall.
contract ExitMath {
    /// @notice What removing `liquidity` from [tl, tu) pays at the given price with NO hook involved: the same maths and
    /// rounding as the PoolManager (round down on removal). Only ever compared with what an exit really paid at the same
    /// instant; never used to price anything.
    function referenceAmounts(uint160 sqrtP, int24 tick, int24 tl, int24 tu, uint128 liquidity)
        external
        pure
        returns (uint256 a0, uint256 a1)
    {
        uint160 sa = TickMath.getSqrtPriceAtTick(tl);
        uint160 sb = TickMath.getSqrtPriceAtTick(tu);
        if (tick < tl) {
            a0 = SqrtPriceMath.getAmount0Delta(sa, sb, liquidity, false);
        } else if (tick < tu) {
            a0 = SqrtPriceMath.getAmount0Delta(sqrtP, sb, liquidity, false);
            a1 = SqrtPriceMath.getAmount1Delta(sa, sqrtP, liquidity, false);
        } else {
            a1 = SqrtPriceMath.getAmount1Delta(sa, sb, liquidity, false);
        }
    }
}
