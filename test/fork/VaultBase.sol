// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console2} from "forge-std/Test.sol";
import {ERC20} from "solmate/src/tokens/ERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";

import {ForkBase, ForkToken} from "./ForkBase.sol";
import {LeadlineVaultHook} from "../../src/vault/LeadlineVaultHook.sol";
import {LeadlineShares} from "../../src/vault/LeadlineShares.sol";
import {HookInspector} from "../../src/inspector/HookInspector.sol";
import {ExitMath} from "../../src/simulator/ExitMath.sol";
import {Verdict} from "../../src/types/ExitReport.sol";
import {Tier} from "../../src/types/Inspection.sol";

import {NormalHook} from "../mocks/hooks/NormalHook.sol";
import {ExitFeeHook} from "../mocks/hooks/ExitFeeHook.sol";
import {ExitLockHook} from "../mocks/hooks/ExitLockHook.sol";
import {BurnOnlyLockHook} from "../mocks/hooks/BurnOnlyLockHook.sol";
import {H4_TimeBomb} from "../mocks/hooks/hostile/H4_TimeBomb.sol";
import {H5_HookProxy, H5_HookImpl} from "../mocks/hooks/hostile/H5_UpgradeableHook.sol";
import {H6_GasGriefer} from "../mocks/hooks/hostile/H6_GasGriefer.sol";
import {H8_AgeGated} from "../mocks/hooks/hostile/H8_AgeGated.sol";
import {H9_AdminFlip} from "../mocks/hooks/hostile/H9_AdminFlip.sol";
import {H10_LockSwitch} from "../mocks/hooks/hostile/H10_LockSwitch.sol";

/// @notice LeadlineVaultHook on a Unichain Sepolia fork (real PoolManager + PositionManager).
/// @notice Shared setup and helpers for the vault fork tests (split across files so each test contract's creation code
/// stays under the 49,152-byte limit: the vault's own creation code is large).
abstract contract VaultBase is ForkBase {
    using PoolIdLibrary for PoolKey;
    using CurrencyLibrary for Currency;

    PoolSwapTest constant SWAP = PoolSwapTest(0x9140a78c1A137c7fF1c151EC8231272aF78a99A4);
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    uint160 constant FLAGS_AGE =
        Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG;
    uint160 constant VAULT_FLAGS =
        Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG;
    int24 constant TL = -1200;
    int24 constant TU = 1200;
    uint128 constant L = 2e20; // ~11.6e18 of each token at price 1 over [-1200, 1200]
    uint256 constant SEED = 100e18;
    uint32 constant MIN_BLOCKS = 2;

    HookInspector insp;
    ExitMath exitMath;
    LeadlineVaultHook vault;
    LeadlineShares shares;
    PoolKey home;
    address owner_ = address(0x0A);
    address curator = address(0xC0);
    address alice = address(0xA1);
    address bob = address(0xB0);
    address eve = address(0xE0);

    function setUp() public virtual {
        _forkSetUp();
        insp = new HookInspector();
        exitMath = new ExitMath();
        vault = _deployVault(Currency.wrap(address(tokenA)), Currency.wrap(address(tokenB)));
        shares = vault.shares();
        home = PoolKey(Currency.wrap(address(tokenA)), Currency.wrap(address(tokenB)), 3000, 60, IHooks(address(vault)));
        PM.initialize(home, SQRT_PRICE_1_1);
        address[4] memory users = [alice, bob, eve, address(this)];
        for (uint256 i; i < users.length; i++) _fund(users[i]);
        vm.prank(alice);
        vault.deposit(0, SEED, SEED, alice);
    }

    // ================================================================ helpers
    function _config(Currency c0, Currency c1) internal view returns (LeadlineVaultHook.Config memory) {
        return LeadlineVaultHook.Config({
            poolManager: PM,
            positionManager: POSM,
            inspector: insp,
            exitMath: exitMath,
            currency0: c0,
            currency1: c1,
            owner: owner_,
            curator: curator,
            maxGasPerPhase: 2_000_000,
            toleranceBps: 1,
            t2CapBps: 50,
            maxPositionBps: 2500,
            firstTrancheBps: 2000,
            probationBlocks: 100,
            probeMaxAge: 300,
            slippageBps: 10,
            minBlocksBetweenEntries: MIN_BLOCKS,
            name: "Leadline Vault A/B",
            symbol: "LLV"
        });
    }

    /// @dev a second vault (same pair) with a custom config, funded by alice, home pool initialised.
    function _vaultWith(LeadlineVaultHook.Config memory c) internal returns (LeadlineVaultHook v, PoolKey memory k) {
        v = LeadlineVaultHook(payable(_deployHook(type(LeadlineVaultHook).creationCode, abi.encode(c), VAULT_FLAGS)));
        k = PoolKey(c.currency0, c.currency1, 3000, 60, IHooks(address(v)));
        PM.initialize(k, SQRT_PRICE_1_1);
        for (uint256 i; i < 3; i++) {
            address u = i == 0 ? alice : i == 1 ? bob : eve;
            vm.startPrank(u);
            tokenA.approve(address(v), type(uint256).max);
            tokenB.approve(address(v), type(uint256).max);
            vm.stopPrank();
        }
        vm.prank(alice);
        v.deposit(0, SEED, SEED, alice);
    }

    function _deployVault(Currency c0, Currency c1) internal returns (LeadlineVaultHook) {
        return LeadlineVaultHook(payable(_deployHook(type(LeadlineVaultHook).creationCode, abi.encode(_config(c0, c1)), VAULT_FLAGS)));
    }

    function _fund(address u) internal {
        ForkToken(address(tokenA)).mint(u, 1e30);
        ForkToken(address(tokenB)).mint(u, 1e30);
        vm.deal(u, 1e24);
        vm.startPrank(u);
        tokenA.approve(address(vault), type(uint256).max);
        tokenB.approve(address(vault), type(uint256).max);
        tokenA.approve(address(SWAP), type(uint256).max);
        tokenB.approve(address(SWAP), type(uint256).max);
        vm.stopPrank();
    }

    function _enter(PoolKey memory k, uint128 liq) internal returns (uint256 idx) {
        vm.roll(block.number + MIN_BLOCKS);
        _approve(vault, k);
        vm.prank(curator);
        idx = vault.enter(k, TL, TU, liq, "");
    }

    function _hookPool(bytes memory creation, bytes memory args, uint160 flags) internal returns (PoolKey memory) {
        return _pool(_deployHook(creation, args, flags), false);
    }

    function _swap(address who, PoolKey memory k, bool zeroForOne, int256 amount) internal {
        vm.prank(who);
        SWAP.swap(
            k,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: amount,
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
    }

    function _value(address who) internal view returns (uint256) {
        return tokenA.balanceOf(who) + tokenB.balanceOf(who); // valued 1:1 (pools start at price 1, 18 decimals)
    }

    /// @dev per-share holdings, scaled by 1e18: liquidity of each position and idle balances.
    function _perShare() internal view returns (uint256[] memory r) {
        uint256 n = vault.positionCount();
        r = new uint256[](n + 2);
        uint256 s = shares.totalSupply();
        for (uint256 i; i < n; i++) {
            (,, uint128 liq,,,,, uint128 em) = vault.positionAt(i);
            r[i] = (uint256(liq - em) * 1e18) / s; // effective liquidity per share
        }
        (uint256 i0, uint256 i1) = vault.idleBalances();
        r[n] = (i0 * 1e18) / s;
        r[n + 1] = (i1 * 1e18) / s;
    }

    function _assertNotDiluted(uint256[] memory before_, string memory why) internal view {
        uint256[] memory after_ = _perShare();
        for (uint256 i; i < before_.length; i++) assertGe(after_[i], before_[i], why);
    }

    function _probeCfg(uint16 first, uint16 max_, uint32 probation, uint32 maxAge)
        internal
        view
        returns (LeadlineVaultHook.Config memory c)
    {
        c = _config(Currency.wrap(address(tokenA)), Currency.wrap(address(tokenB)));
        c.firstTrancheBps = first;
        c.maxPositionBps = max_;
        c.probationBlocks = probation;
        c.probeMaxAge = maxAge;
        c.minBlocksBetweenEntries = 0;
    }

    function _approve(LeadlineVaultHook v, PoolKey memory k) internal {
        vm.prank(owner_);
        v.setPoolApproved(k.toId(), true);
    }

    function _enterIn(LeadlineVaultHook v, PoolKey memory k, uint128 liq) internal returns (uint256) {
        _approve(v, k);
        vm.prank(curator);
        return v.enter(k, TL, TU, liq, "");
    }

    function _state(LeadlineVaultHook v, uint256 i) internal view returns (uint64 lastProbe, bool quarantined, uint128 liq) {
        (,, liq,,, lastProbe, quarantined,) = v.positionAt(i);
    }

    function _bookOf(LeadlineVaultHook v, uint256 i) internal view returns (uint256 b0, uint256 b1) {
        (,,, b0, b1,,,) = v.positionAt(i);
    }

    function _effPerShare(LeadlineVaultHook v) internal view returns (uint256[] memory r) {
        uint256 n = v.positionCount();
        r = new uint256[](n + 2);
        uint256 sup = v.shares().totalSupply();
        for (uint256 i; i < n; i++) {
            (,, uint128 liq,,,, , uint128 em) = v.positionAt(i);
            r[i] = (uint256(liq - em) * 1e18) / sup;
        }
        (uint256 i0, uint256 i1) = v.idleBalances();
        r[n] = (i0 * 1e18) / sup;
        r[n + 1] = (i1 * 1e18) / sup;
    }

    function _fairWithdrawValue(address who, uint256 bal) internal returns (uint256 v) {
        uint256 snap = vm.snapshotState();
        uint256 before_ = _value(who);
        vm.prank(who);
        vault.withdraw(bal, 0, 0, who);
        v = _value(who) - before_;
        vm.revertToState(snap);
    }
}
