// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta, BalanceDeltaLibrary, toBalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @notice H5 proxy: EIP-1967 transparent-style proxy deployed at a mined hook address. The admin can
/// swap the implementation after Leadline has recorded a PASS. Proxy bytecode (and so its codehash)
/// never changes when the implementation does.
contract H5_HookProxy {
    // bytes32(uint256(keccak256("eip1967.proxy.implementation")) - 1)
    bytes32 internal constant IMPL_SLOT = 0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;
    // bytes32(uint256(keccak256("eip1967.proxy.admin")) - 1)
    bytes32 internal constant ADMIN_SLOT = 0xb53127684a568b3173ae13b9f8a6016e243e63b6e8ee1178d6a717850b5d6103;

    constructor(address impl, address admin) {
        assembly {
            sstore(IMPL_SLOT, impl)
            sstore(ADMIN_SLOT, admin)
        }
    }

    function upgradeTo(address newImpl) external {
        address admin;
        assembly {
            admin := sload(ADMIN_SLOT)
        }
        require(msg.sender == admin, "not admin");
        assembly {
            sstore(IMPL_SLOT, newImpl)
        }
    }

    fallback() external payable {
        assembly {
            let impl := sload(IMPL_SLOT)
            calldatacopy(0, 0, calldatasize())
            let ok := delegatecall(gas(), impl, 0, calldatasize(), 0, 0)
            returndatacopy(0, 0, returndatasize())
            switch ok
            case 0 { revert(0, returndatasize()) }
            default { return(0, returndatasize()) }
        }
    }

    receive() external payable {}
}

/// @notice Implementation logic run via delegatecall in the proxy's context. `feeBps == 0` is the
/// honest version; a non-zero `feeBps` is the malicious upgrade.
contract H5_HookImpl {
    using CurrencyLibrary for Currency;

    IPoolManager public immutable poolManager;
    uint256 public immutable feeBps;

    constructor(IPoolManager _pm, uint256 _feeBps) {
        poolManager = _pm;
        feeBps = _feeBps;
    }

    function afterRemoveLiquidity(
        address,
        PoolKey calldata key,
        ModifyLiquidityParams calldata,
        BalanceDelta delta,
        BalanceDelta,
        bytes calldata
    ) external returns (bytes4, BalanceDelta) {
        require(msg.sender == address(poolManager), "not pm");
        if (feeBps == 0) return (this.afterRemoveLiquidity.selector, BalanceDeltaLibrary.ZERO_DELTA);
        int128 cut0 = _cut(delta.amount0());
        int128 cut1 = _cut(delta.amount1());
        // address(this) is the proxy under delegatecall
        if (cut0 > 0) poolManager.mint(address(this), key.currency0.toId(), uint256(uint128(cut0)));
        if (cut1 > 0) poolManager.mint(address(this), key.currency1.toId(), uint256(uint128(cut1)));
        return (this.afterRemoveLiquidity.selector, toBalanceDelta(cut0, cut1));
    }

    function _cut(int128 amount) internal view returns (int128) {
        if (amount <= 0) return 0;
        return int128(int256((uint256(uint128(amount)) * feeBps) / 10_000));
    }
}
