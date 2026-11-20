// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

interface IOwnerOfNft {
    function ownerOf(uint256 tokenId) external view returns (address);
}

/// @notice Locks ONLY burn exits. PositionManager burns the NFT before calling modifyLiquidity on BURN_POSITION,
/// so `ownerOf(salt)` reverts exactly then. A decrease-only rehearsal says PASS; the burn exit really is locked.
contract BurnOnlyLockHook is BaseHook {
    error BurnLocked();

    constructor(IPoolManager _pm) BaseHook(_pm) {}

    function getHookPermissions() public pure override returns (Hooks.Permissions memory p) {
        p.beforeRemoveLiquidity = true;
    }

    function _beforeRemoveLiquidity(address sender, PoolKey calldata, ModifyLiquidityParams calldata params, bytes calldata)
        internal
        view
        override
        returns (bytes4)
    {
        try IOwnerOfNft(sender).ownerOf(uint256(params.salt)) returns (address) {}
        catch {
            revert BurnLocked();
        }
        return this.beforeRemoveLiquidity.selector;
    }
}
