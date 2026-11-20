// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

/// @notice Which route the rehearsal took into the PoolManager.
enum Path {
    DIRECT, // simulator calls PoolManager.modifyLiquidity itself: hook sees sender = simulator
    POSITION_MANAGER // add/remove are PositionManager actions: hook sees sender = PositionManager (real path)
}

/// @notice Which withdrawal action was rehearsed. A hook can tell them apart: BURN_POSITION burns the NFT
/// before PoolManager.modifyLiquidity runs (PositionManager.sol:431 vs :444), DECREASE_LIQUIDITY does not.
enum ExitPath {
    DECREASE, // DECREASE_LIQUIDITY (position NFT survives)
    BURN // BURN_POSITION (position NFT is burnt first)
}

enum Verdict {
    PASS,
    BLOCK_FEE, // exit pays out less than the deposit cost, beyond rounding
    BLOCK_LOCK, // withdrawal reverted
    BLOCK_ADD, // deposit reverted: cannot get in at all
    BLOCK_FAILED // gas exhaustion / returndata bomb: blocked, never PASS
}

/// @notice What the rehearsal measured. All amounts are token units of the pool's currencies.
struct ExitReport {
    Verdict verdict; // classified with `DEFAULT_TOLERANCE_BPS`; re-classify with ExitSimulator.classify
    Path path;
    ExitPath exitPath;
    PoolId poolId;
    address hook;
    uint256 added0; // what the deposit cost (caller delta magnitude)
    uint256 added1;
    uint256 returned0; // what the withdrawal paid
    uint256 returned1;
    uint256 haircut0; // added - returned, floored at 0
    uint256 haircut1;
    uint256 haircutBps; // max over both tokens
    int256 hookClaims0; // change in the hook's ERC6909 claims during the rehearsal (the hook's cut)
    int256 hookClaims1;
    bool addReverted;
    bool removeReverted;
    bytes4 addRevertSelector; // the hook's own error, unwrapped from the PoolManager's WrappedError
    bytes4 removeRevertSelector;
    bool outOfGas; // a phase used >= 90% of its gas cap
    bool returndataTruncated; // a revert returned more data than we are willing to copy
    bool priceMoved; // slot0 sqrtPrice differs before the add and after the remove
    uint256 gasUsedAdd;
    uint256 gasUsedRemove;
    uint256 tokenId; // PositionManager path only
    uint64 blockNumber;
    bytes32 hookCodeHash;
}

/// @notice What to rehearse: a deposit of `liquidity` over [tickLower, tickUpper) on `key`, with `hookData`
/// forwarded on both the add and the remove.
struct RehearseParams {
    PoolKey key;
    int24 tickLower;
    int24 tickUpper;
    uint128 liquidity;
    bytes hookData;
}
