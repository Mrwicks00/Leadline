// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {VerdictRegistry} from "../../src/registry/VerdictRegistry.sol";
import {ExitSimulator} from "../../src/simulator/ExitSimulator.sol";
import {HookInspector} from "../../src/inspector/HookInspector.sol";
import {Verdict, RehearseParams} from "../../src/types/ExitReport.sol";
import {RegistryVerdict} from "../../src/types/Record.sol";

/// @notice Pure registry logic; no fork.
contract VerdictRegistryCombineTest is Test {
    VerdictRegistry reg;

    function setUp() public {
        ExitSimulator sim = new ExitSimulator(IPoolManager(address(1)), IPositionManager(address(2)), 3_000_000);
        reg = new VerdictRegistry(sim, new HookInspector(), 30, 1, 50);
    }

    function test_constructorValidation() public {
        ExitSimulator sim = reg.simulator();
        HookInspector insp = reg.inspector();
        vm.expectRevert(VerdictRegistry.ZeroAddress.selector);
        new VerdictRegistry(ExitSimulator(address(0)), insp, 1, 1, 1);
        vm.expectRevert(VerdictRegistry.ZeroAddress.selector);
        new VerdictRegistry(sim, HookInspector(address(0)), 1, 1, 1);
        vm.expectRevert(VerdictRegistry.InvalidConfig.selector);
        new VerdictRegistry(sim, insp, 0, 1, 1);
        vm.expectRevert(VerdictRegistry.InvalidConfig.selector);
        new VerdictRegistry(sim, insp, 1, 10_001, 1);
        vm.expectRevert(VerdictRegistry.InvalidConfig.selector);
        new VerdictRegistry(sim, insp, 1, 1, 10_001);
        vm.expectRevert(VerdictRegistry.InvalidConfig.selector);
        new VerdictRegistry(sim, insp, 301, 1, 1); // L7: no long windows
    }

    function test_combine_passOnlyWhenBothPassAndAdmitted() public view {
        assertEq(uint256(reg.combine(Verdict.PASS, Verdict.PASS, true)), uint256(RegistryVerdict.PASS));
        assertEq(uint256(reg.combine(Verdict.PASS, Verdict.PASS, false)), uint256(RegistryVerdict.BLOCK_RISK));
    }

    function test_combine_oneBadExitBlocks() public view {
        assertEq(uint256(reg.combine(Verdict.PASS, Verdict.BLOCK_LOCK, true)), uint256(RegistryVerdict.BLOCK_LOCK));
        assertEq(uint256(reg.combine(Verdict.BLOCK_FEE, Verdict.PASS, true)), uint256(RegistryVerdict.BLOCK_FEE));
    }

    function test_combine_severityOrder() public view {
        assertEq(uint256(reg.combine(Verdict.BLOCK_FEE, Verdict.BLOCK_LOCK, true)), uint256(RegistryVerdict.BLOCK_LOCK));
        assertEq(uint256(reg.combine(Verdict.BLOCK_LOCK, Verdict.BLOCK_FAILED, true)), uint256(RegistryVerdict.BLOCK_FAILED));
        assertEq(uint256(reg.combine(Verdict.BLOCK_FAILED, Verdict.BLOCK_ADD, true)), uint256(RegistryVerdict.BLOCK_ADD));
    }

    /// @dev never PASS unless both exits PASS and the tier is admitted; never UNVERIFIED from a fresh combine.
    function testFuzz_combine_neverFalsePass(uint8 d, uint8 b, bool admitted) public view {
        Verdict dv = Verdict(bound(d, 0, 4));
        Verdict bv = Verdict(bound(b, 0, 4));
        RegistryVerdict r = reg.combine(dv, bv, admitted);
        assertTrue(r != RegistryVerdict.UNVERIFIED);
        if (r == RegistryVerdict.PASS) assertTrue(dv == Verdict.PASS && bv == Verdict.PASS && admitted);
        if (dv == Verdict.PASS && bv == Verdict.PASS && admitted) assertEq(uint256(r), uint256(RegistryVerdict.PASS));
        // symmetric in the two exits
        assertEq(uint256(r), uint256(reg.combine(bv, dv, admitted)));
    }

    function test_canonicalParams_alignedFullRange() public view {
        for (uint256 i; i < 4; i++) {
            int24 spacing = i == 0 ? int24(1) : i == 1 ? int24(10) : i == 2 ? int24(60) : int24(200);
            PoolKey memory k = PoolKey(Currency.wrap(address(1)), Currency.wrap(address(2)), 3000, spacing, IHooks(address(0)));
            RehearseParams memory p = reg.canonicalParams(k, 2 ** 96);
            assertEq(p.tickLower, TickMath.minUsableTick(spacing));
            assertEq(p.tickUpper, TickMath.maxUsableTick(spacing));
            assertEq(p.tickLower % spacing, 0);
            assertEq(p.tickUpper % spacing, 0);
            assertApproxEqRel(p.liquidity, reg.CANONICAL_LIQUIDITY(), 0.01e18, "price 1: liquidity ~ target amount");
            assertEq(p.hookData.length, 0);
        }
    }

    function test_paramsHash_distinguishesHookDataAndAmounts() public view {
        PoolKey memory k = PoolKey(Currency.wrap(address(1)), Currency.wrap(address(2)), 3000, 60, IHooks(address(0)));
        RehearseParams memory a = reg.canonicalParams(k, 2 ** 96);
        RehearseParams memory b = reg.canonicalParams(k, 2 ** 96);
        assertEq(reg.paramsHash(a), reg.paramsHash(b));
        b.hookData = hex"01";
        assertTrue(reg.paramsHash(a) != reg.paramsHash(b));
        b.hookData = "";
        b.liquidity = a.liquidity + 1;
        assertTrue(reg.paramsHash(a) != reg.paramsHash(b));
    }

    function test_unrecordedIsUnverified() public view {
        (RegistryVerdict v, ) = reg.verdictOf(PoolId.wrap(bytes32(0)), bytes32(0), 100);
        assertEq(uint256(v), uint256(RegistryVerdict.UNVERIFIED));
    }

    /// @dev L11: at any price the standard deposit fits (no overflow, no zero) and costs about the target in the larger
    /// token. Checked with the same maths the PoolManager uses (SqrtPriceMath).
    function testFuzz_L11_sizedLiquidity_fitsAtAnyPrice(uint160 sqrtP) public view {
        sqrtP = uint160(bound(sqrtP, TickMath.MIN_SQRT_PRICE + 1, TickMath.MAX_SQRT_PRICE - 1));
        int24 tl = TickMath.minUsableTick(60);
        int24 tu = TickMath.maxUsableTick(60);
        uint128 l = reg.sizedLiquidity(sqrtP, tl, tu, 1e18);
        assertGt(l, 0);
        int24 tick = TickMath.getTickAtSqrtPrice(sqrtP);
        uint256 a0 = SqrtPriceMath.getAmount0Delta(sqrtP, TickMath.getSqrtPriceAtTick(tu), l, true);
        uint256 a1 = SqrtPriceMath.getAmount1Delta(TickMath.getSqrtPriceAtTick(tl), sqrtP, l, true);
        assertLe(a0, uint256(uint128(type(int128).max)), "token0 amount fits int128");
        assertLe(a1, uint256(uint128(type(int128).max)), "token1 amount fits int128");
        tick; // price range covered by the fuzz bound
        uint256 larger = a0 > a1 ? a0 : a1;
        if (l > 1) assertLe(larger, 2e18, "never far above the target (unless even the minimum liquidity costs more)");
    }

    function test_L11_extremePrices_fitWhereFixedLiquidityDidNot() public view {
        // price 1e12 (a 6-decimal token vs an 18-decimal one) and its inverse: a fixed 1e18 liquidity would cost 1e24+
        uint160 hi = uint160(TickMath.getSqrtPriceAtTick(276_000)); // price ~1e12
        uint160 lo = uint160(TickMath.getSqrtPriceAtTick(-276_000));
        for (uint256 i; i < 2; i++) {
            uint160 sp = i == 0 ? hi : lo;
            uint128 l = reg.sizedLiquidity(sp, TickMath.minUsableTick(60), TickMath.maxUsableTick(60), 1e18);
            uint256 a0 = SqrtPriceMath.getAmount0Delta(sp, TickMath.getSqrtPriceAtTick(TickMath.maxUsableTick(60)), l, true);
            uint256 a1 = SqrtPriceMath.getAmount1Delta(TickMath.getSqrtPriceAtTick(TickMath.minUsableTick(60)), sp, l, true);
            assertLe(a0 > a1 ? a0 : a1, 2e18);
            assertGt(a0 > a1 ? a0 : a1, 5e17, "and it is not rounded to nothing");
        }
    }
}
