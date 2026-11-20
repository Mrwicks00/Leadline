// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";

/// @notice beforeRemoveLiquidity hook with an owner who can pause exits (an admin power; no proxy).
contract OwnedPausableHook is BaseHook {
    address public owner;
    bool public paused;

    constructor(IPoolManager _pm, address _owner) BaseHook(_pm) {
        owner = _owner;
    }

    function setPaused(bool p) external {
        require(msg.sender == owner, "owner");
        paused = p;
    }

    function getHookPermissions() public pure override returns (Hooks.Permissions memory p) {
        p.beforeRemoveLiquidity = true;
    }

    function _beforeRemoveLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        internal
        view
        override
        returns (bytes4)
    {
        require(!paused, "paused");
        return this.beforeRemoveLiquidity.selector;
    }
}

/// @notice beforeRemoveLiquidity hook advertising IAccessControl via ERC-165.
contract AccessControlledHook is BaseHook {
    constructor(IPoolManager _pm) BaseHook(_pm) {}

    function supportsInterface(bytes4 id) external pure returns (bool) {
        return id == type(IAccessControl).interfaceId || id == 0x01ffc9a7;
    }

    function getHookPermissions() public pure override returns (Hooks.Permissions memory p) {
        p.beforeRemoveLiquidity = true;
    }

    function _beforeRemoveLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        internal
        pure
        override
        returns (bytes4)
    {
        return this.beforeRemoveLiquidity.selector;
    }
}

/// @notice Probe griefers: owner() burns all gas / returns a returndata bomb.
contract ProbeGriefer {
    bool public immutable bomb;

    constructor(bool _bomb) {
        bomb = _bomb;
    }

    fallback() external {
        if (bomb) {
            assembly {
                return(0, 100000)
            }
        }
        assembly {
            for {} 1 {} {}
        }
    }
}
