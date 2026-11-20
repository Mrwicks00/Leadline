// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "solmate/src/tokens/ERC20.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {HookMiner} from "@uniswap/v4-periphery/test/shared/HookMiner.sol";

contract ForkToken is ERC20 {
    constructor(string memory n) ERC20(n, n, 18) {}

    function mint(address to, uint256 a) external {
        _mint(to, a);
    }
}

/// @notice Shared fork plumbing for Phase 3+ tests (real Unichain Sepolia PoolManager + PositionManager).
/// Section A's ProofFork.t.sol keeps its own copy of these helpers.
abstract contract ForkBase is Test {
    IPoolManager constant PM = IPoolManager(0x00B036B58a818B1BC34d502D3fE730Db729e62AC);
    IPositionManager constant POSM = IPositionManager(0xf969Aee60879C54bAAed9F3eD26147Db216Fd664);
    uint160 constant SQRT_PRICE_1_1 = 79228162514264337593543950336;
    uint160 constant FLAGS_NORMAL = Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG;
    uint160 constant FLAGS_FEE = Hooks.AFTER_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG;
    uint160 constant FLAGS_LOCK = Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG;

    ERC20 tokenA;
    ERC20 tokenB;

    /// @dev Fork block. Pinned (VERIFY V-04 block) so runs are deterministic and Foundry caches RPC state; set env
    /// FORK_BLOCK=0 to fork the latest block instead.
    uint256 internal constant DEFAULT_FORK_BLOCK = 68_304_454;

    function _forkSetUp() internal {
        uint256 blockNo = vm.envOr("FORK_BLOCK", DEFAULT_FORK_BLOCK);
        string memory rpc = vm.envOr("UNICHAIN_SEPOLIA_RPC", string("https://sepolia.unichain.org"));
        if (blockNo == 0) vm.createSelectFork(rpc);
        else vm.createSelectFork(rpc, blockNo);
        assertEq(block.chainid, 1301, "not Unichain Sepolia");
        ForkToken a = new ForkToken("A");
        ForkToken b = new ForkToken("B");
        (tokenA, tokenB) =
            address(a) < address(b) ? (ERC20(address(a)), ERC20(address(b))) : (ERC20(address(b)), ERC20(address(a)));
    }

    function _deployHook(bytes memory creation, bytes memory args, uint160 flags) internal returns (address hook) {
        (address expected, bytes32 salt) = HookMiner.find(address(this), flags, creation, args);
        bytes memory code = abi.encodePacked(creation, args);
        assembly {
            hook := create2(0, add(code, 0x20), mload(code), salt)
        }
        require(hook == expected && hook != address(0), "hook deploy");
        require(uint160(hook) & Hooks.ALL_HOOK_MASK == flags, "flags");
    }

    function _key(address hook, bool native, int24 spacing) internal view returns (PoolKey memory k) {
        k = PoolKey({
            currency0: native ? Currency.wrap(address(0)) : Currency.wrap(address(tokenA)),
            currency1: native ? Currency.wrap(address(tokenA)) : Currency.wrap(address(tokenB)),
            fee: 3000,
            tickSpacing: spacing,
            hooks: IHooks(hook)
        });
    }

    /// @dev initialize (no liquidity needed: the rehearsal mints its own position).
    function _pool(address hook, bool native) internal returns (PoolKey memory k) {
        return _poolWithSpacing(hook, native, 60);
    }

    function _poolWithSpacing(address hook, bool native, int24 spacing) internal returns (PoolKey memory k) {
        k = _key(hook, native, spacing);
        PM.initialize(k, SQRT_PRICE_1_1);
    }
}
