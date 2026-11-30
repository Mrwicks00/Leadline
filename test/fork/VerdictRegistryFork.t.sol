// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {H11_PartialAware} from "../mocks/hooks/hostile/H11_PartialAware.sol";
import {console2} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";

import {ForkBase} from "./ForkBase.sol";
import {VerdictRegistry} from "../../src/registry/VerdictRegistry.sol";
import {ExitSimulator} from "../../src/simulator/ExitSimulator.sol";
import {HookInspector} from "../../src/inspector/HookInspector.sol";
import {ExitReport, Verdict, RehearseParams} from "../../src/types/ExitReport.sol";
import {Tier} from "../../src/types/Inspection.sol";
import {RegistryVerdict, StoredVerdict} from "../../src/types/Record.sol";

import {NormalHook} from "../mocks/hooks/NormalHook.sol";
import {ExitFeeHook} from "../mocks/hooks/ExitFeeHook.sol";
import {ExitLockHook} from "../mocks/hooks/ExitLockHook.sol";
import {BurnOnlyLockHook} from "../mocks/hooks/BurnOnlyLockHook.sol";
import {H3_HookDataAware} from "../mocks/hooks/hostile/H3_HookDataAware.sol";
import {H4_TimeBomb} from "../mocks/hooks/hostile/H4_TimeBomb.sol";
import {H5_HookProxy, H5_HookImpl} from "../mocks/hooks/hostile/H5_UpgradeableHook.sol";
import {H6_GasGriefer} from "../mocks/hooks/hostile/H6_GasGriefer.sol";
import {H7_Reentrant} from "../mocks/hooks/hostile/H7_Reentrant.sol";

/// @notice VerdictRegistry against the real Unichain Sepolia PoolManager / PositionManager.
contract VerdictRegistryForkTest is ForkBase {
    using PoolIdLibrary for PoolKey;

    uint64 constant MAX_AGE = 30;
    uint256 constant FEE_BPS = 500;

    ExitSimulator sim;
    HookInspector insp;
    VerdictRegistry reg;
    address alice = address(0xA11CE);

    function setUp() public {
        _forkSetUp();
        sim = new ExitSimulator(PM, POSM, 3_000_000);
        insp = new HookInspector();
        reg = new VerdictRegistry(sim, insp, MAX_AGE, 1, 50);
    }

    function _normal() internal returns (address) {
        return _deployHook(type(NormalHook).creationCode, abi.encode(PM), FLAGS_NORMAL);
    }

    function _fee() internal returns (address) {
        return _deployHook(type(ExitFeeHook).creationCode, abi.encode(PM, FEE_BPS), FLAGS_FEE);
    }

    function _latest(PoolKey memory k) internal view returns (RegistryVerdict v, StoredVerdict memory r) {
        return reg.latest(k.toId());
    }

    // ---------------------------------------------------------------- verdicts
    function test_normal_pass_T1() public {
        PoolKey memory k = _pool(_normal(), false);
        vm.recordLogs();
        uint256 g0 = gasleft();
        RegistryVerdict ret = reg.recordCanonical(k);
        console2.log("recordCanonical gas (first: scan + 3 new slots)", g0 - gasleft());
        assertEq(uint256(ret), uint256(RegistryVerdict.PASS));
        (RegistryVerdict v, StoredVerdict memory r) = _latest(k);
        assertEq(uint256(v), uint256(RegistryVerdict.PASS));
        assertEq(uint256(r.tier), uint256(Tier.T1));
        assertEq(uint256(r.decreaseVerdict), uint256(Verdict.PASS));
        assertEq(uint256(r.burnVerdict), uint256(Verdict.PASS));
        assertEq(r.blockNumber, block.number);
        assertEq(r.hook, address(k.hooks));
        assertEq(r.hookCodeHash, address(k.hooks).codehash);
        assertFalse(r.upgradeable);
        assertLe(r.haircutBps, 1);
        assertEq(NormalHook(address(k.hooks)).removeCount(), 0, "rehearsal left hook state behind");
    }

    function test_noHookPool_pass_T0() public {
        PoolKey memory k = _pool(address(0), false);
        assertEq(uint256(reg.recordCanonical(k)), uint256(RegistryVerdict.PASS));
        (, StoredVerdict memory r) = _latest(k);
        assertEq(uint256(r.tier), uint256(Tier.T0));
    }

    function test_native_normalPass_feeBlocked() public {
        assertEq(uint256(reg.recordCanonical(_pool(_normal(), true))), uint256(RegistryVerdict.PASS));
        PoolKey memory k = _pool(_fee(), true);
        assertEq(uint256(reg.recordCanonical(k)), uint256(RegistryVerdict.BLOCK_FEE));
    }

    function test_exitFee_blockFee_T2_haircut() public {
        PoolKey memory k = _pool(_fee(), false);
        reg.recordCanonical(k);
        (RegistryVerdict v, StoredVerdict memory r) = _latest(k);
        assertEq(uint256(v), uint256(RegistryVerdict.BLOCK_FEE));
        assertEq(uint256(r.tier), uint256(Tier.T2));
        assertApproxEqAbs(r.haircutBps, FEE_BPS, 1);
        assertEq(uint256(r.decreaseVerdict), uint256(Verdict.BLOCK_FEE));
        assertEq(uint256(r.burnVerdict), uint256(Verdict.BLOCK_FEE));
    }

    function test_exitLock_blockLock() public {
        address h = _deployHook(type(ExitLockHook).creationCode, abi.encode(PM, type(uint256).max), FLAGS_LOCK);
        PoolKey memory k = _pool(h, false);
        assertEq(uint256(reg.recordCanonical(k)), uint256(RegistryVerdict.BLOCK_LOCK));
    }

    function test_burnOnlyLock_blockedEvenThoughDecreasePasses() public {
        address h = _deployHook(type(BurnOnlyLockHook).creationCode, abi.encode(PM), FLAGS_LOCK);
        PoolKey memory k = _pool(h, false);
        reg.recordCanonical(k);
        (RegistryVerdict v, StoredVerdict memory r) = _latest(k);
        assertEq(uint256(v), uint256(RegistryVerdict.BLOCK_LOCK));
        assertEq(uint256(r.decreaseVerdict), uint256(Verdict.PASS));
        assertEq(uint256(r.burnVerdict), uint256(Verdict.BLOCK_LOCK));
    }

    function test_H5_honestProxy_passesRehearsalButBlockRisk_thenFeeAfterUpgrade() public {
        H5_HookImpl honest = new H5_HookImpl(PM, 0);
        H5_HookImpl evil = new H5_HookImpl(PM, FEE_BPS);
        address proxy = _deployHook(type(H5_HookProxy).creationCode, abi.encode(address(honest), address(this)), FLAGS_FEE);
        PoolKey memory k = _pool(proxy, false);
        reg.recordCanonical(k);
        (RegistryVerdict v, StoredVerdict memory r) = _latest(k);
        assertEq(uint256(v), uint256(RegistryVerdict.BLOCK_RISK), "rehearsal passes but upgradeable => blocked");
        assertEq(uint256(r.tier), uint256(Tier.T3));
        assertTrue(r.upgradeable);
        assertEq(uint256(r.decreaseVerdict), uint256(Verdict.PASS));
        H5_HookProxy(payable(proxy)).upgradeTo(address(evil));
        assertEq(uint256(reg.recordCanonical(k)), uint256(RegistryVerdict.BLOCK_FEE), "re-record sees the new fee");
        assertEq(uint256(_tier(k)), uint256(Tier.T3), "stays T3");
    }

    function _tier(PoolKey memory k) internal view returns (Tier) {
        (, StoredVerdict memory r) = _latest(k);
        return r.tier;
    }

    function test_uninitializedPool_blockAdd() public {
        PoolKey memory k = _key(_normal(), false, 60); // never initialized
        assertEq(uint256(reg.recordCanonical(k)), uint256(RegistryVerdict.BLOCK_ADD));
    }

    function test_tickSpacings() public {
        int24[3] memory sp = [int24(1), int24(10), int24(200)];
        address h = _normal();
        for (uint256 i; i < 3; i++) {
            PoolKey memory k = _poolWithSpacing(h, false, sp[i]);
            assertEq(uint256(reg.recordCanonical(k)), uint256(RegistryVerdict.PASS), "spacing");
        }
    }

    // ---------------------------------------------------------------- freshness
    function test_freshness_staleIsUnverified() public {
        PoolKey memory k = _pool(_normal(), false);
        reg.recordCanonical(k);
        vm.roll(block.number + MAX_AGE);
        (RegistryVerdict v,) = _latest(k);
        assertEq(uint256(v), uint256(RegistryVerdict.PASS), "fresh at exactly maxAge");
        vm.roll(block.number + 1);
        (v,) = _latest(k);
        assertEq(uint256(v), uint256(RegistryVerdict.UNVERIFIED), "stale one block later");
        (v,) = reg.latest(k.toId(), 1000);
        assertEq(uint256(v), uint256(RegistryVerdict.PASS), "caller can choose a longer window");
        (v,) = reg.latest(k.toId(), 0);
        assertEq(uint256(v), uint256(RegistryVerdict.UNVERIFIED), "or same-block only");
    }

    function test_neverRecorded_unverified() public {
        PoolKey memory k = _pool(_normal(), false);
        (RegistryVerdict v, StoredVerdict memory r) = _latest(k);
        assertEq(uint256(v), uint256(RegistryVerdict.UNVERIFIED));
        assertEq(r.blockNumber, 0);
    }

    function test_H4_timeBomb_staleThenFlipsAfterReRecord() public {
        uint256 bomb = block.number + 10;
        address h = _deployHook(type(H4_TimeBomb).creationCode, abi.encode(PM, FEE_BPS, bomb), FLAGS_FEE);
        PoolKey memory k = _pool(h, false);
        assertEq(uint256(reg.recordCanonical(k)), uint256(RegistryVerdict.PASS), "honest before the bomb");
        vm.roll(bomb + 1);
        (RegistryVerdict v,) = _latest(k);
        assertEq(uint256(v), uint256(RegistryVerdict.PASS), "WITHIN maxAge the old PASS is still served: the limit (H4)");
        assertEq(uint256(reg.recordCanonical(k)), uint256(RegistryVerdict.BLOCK_FEE), "re-record flips it");
        (v,) = _latest(k);
        assertEq(uint256(v), uint256(RegistryVerdict.BLOCK_FEE));
    }

    // ---------------------------------------------------------------- poisoning / permissionless
    function test_poisoning_customParamsCannotOverwriteCanonical() public {
        address h = _deployHook(
            type(H3_HookDataAware).creationCode,
            abi.encode(PM, FEE_BPS, H3_HookDataAware.Mode.EMPTY_IS_HOSTILE, bytes32(0)),
            FLAGS_FEE
        );
        PoolKey memory k = _pool(h, false);
        assertEq(uint256(reg.recordCanonical(k)), uint256(RegistryVerdict.BLOCK_FEE));

        // an attacker records with friendly hookData: honest hook behaviour => PASS, stored under ITS OWN hash
        RehearseParams memory p = reg.canonicalParams(k);
        p.hookData = hex"01";
        vm.prank(alice);
        assertEq(uint256(reg.record(p)), uint256(RegistryVerdict.PASS));

        (RegistryVerdict v,) = _latest(k);
        assertEq(uint256(v), uint256(RegistryVerdict.BLOCK_FEE), "canonical verdict untouched");
        (v,) = reg.verdictOf(k.toId(), reg.paramsHash(p), MAX_AGE);
        assertEq(uint256(v), uint256(RegistryVerdict.PASS), "the custom record exists, but only for those params");
    }

    function test_customParamsEqualToCanonical_updateCanonical() public {
        PoolKey memory k = _pool(_normal(), false);
        vm.prank(alice);
        reg.record(reg.canonicalParams(k));
        (RegistryVerdict v,) = _latest(k);
        assertEq(uint256(v), uint256(RegistryVerdict.UNVERIFIED), "one shape is not enough (L6): the others are missing");
        assertEq(reg.canonicalHashOf(k.toId()), reg.paramsHash(reg.canonicalParams(k)));
        reg.recordCanonical(k);
        (v,) = _latest(k);
        assertEq(uint256(v), uint256(RegistryVerdict.PASS));
    }

    // ---- limit 11 (task 39): extreme prices still rehearse (a fixed 1e18 liquidity overflowed int128 there)
    function test_L11_extremePricePools_readPass_notBlockAdd() public {
        int24[3] memory ticks = [int24(880_000), int24(-880_000), int24(276_000)];
        for (uint256 i; i < 3; i++) {
            PoolKey memory k = _key(_normal(), false, 60);
            k.fee = uint24(500 + i); // a distinct pool each time
            PM.initialize(k, TickMath.getSqrtPriceAtTick(ticks[i]));
            assertEq(uint256(reg.recordCanonical(k)), uint256(RegistryVerdict.PASS), "extreme price still PASS");
            (RegistryVerdict v,) = _latest(k);
            assertEq(uint256(v), uint256(RegistryVerdict.PASS));
        }
    }

    // ---- limit 6 (task 34): several standard shapes, worst wins
    function test_L6_shapes_areDistinct() public {
        PoolKey memory k = _pool(_normal(), false);
        reg.recordCanonical(k);
        RehearseParams[4] memory sh = reg.canonicalShapes(k);
        for (uint256 i; i < 4; i++) {
            for (uint256 j = i + 1; j < 4; j++) assertTrue(reg.paramsHash(sh[i]) != reg.paramsHash(sh[j]), "distinct");
            (RegistryVerdict v,) = reg.verdictOf(k.toId(), reg.paramsHash(sh[i]), MAX_AGE);
            assertEq(uint256(v), uint256(RegistryVerdict.PASS), "every shape recorded");
        }
    }

    function test_L6_hookThatChargesOnlySmallSizes_isCaughtByWorstShape() public {
        // honest at 1e18 (the old single canonical shape), 5% exit charge below 1e15
        uint160 flags = Hooks.AFTER_ADD_LIQUIDITY_FLAG | Hooks.AFTER_ADD_LIQUIDITY_RETURNS_DELTA_FLAG
            | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG;
        address h = _deployHook(type(H11_PartialAware).creationCode, abi.encode(PM, uint128(1e15), 0, 500, address(1)), flags);
        PoolKey memory k = _pool(h, false);
        (RegistryVerdict one,) = reg.verdictOf(k.toId(), reg.paramsHash(reg.canonicalParams(k)), MAX_AGE);
        reg.record(reg.canonicalParams(k));
        (one,) = reg.verdictOf(k.toId(), reg.paramsHash(reg.canonicalParams(k)), MAX_AGE);
        assertEq(uint256(one), uint256(RegistryVerdict.PASS), "the single standard shape alone is fooled");
        RegistryVerdict worst = reg.recordCanonical(k);
        assertEq(uint256(worst), uint256(RegistryVerdict.BLOCK_FEE), "the small shape exposes the charge");
        (RegistryVerdict v,) = _latest(k);
        assertEq(uint256(v), uint256(RegistryVerdict.BLOCK_FEE), "worst shape wins");
    }

    function test_permissionless_anyoneCanRecord_eventsEmitted() public {
        PoolKey memory k = _pool(_fee(), false);
        vm.recordLogs();
        vm.prank(alice);
        reg.recordCanonical(k);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool recorded;
        bool published;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter != address(reg)) continue;
            if (logs[i].topics[0] == VerdictRegistry.Recorded.selector) recorded = true;
            if (logs[i].topics[0] == VerdictRegistry.ReportsPublished.selector) published = true;
        }
        assertTrue(recorded && published, "events");
    }

    // ---------------------------------------------------------------- adversarial: gas + reentrancy
    function test_H6_gasGriefer_blockFailed_registryNotBricked() public {
        address h = _deployHook(
            type(H6_GasGriefer).creationCode,
            abi.encode(PM, H6_GasGriefer.Mode.REMOVE_BURN_ALL_GAS),
            Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG
        );
        PoolKey memory k = _pool(h, false);
        H6_GasGriefer(h).arm();
        uint256 g0 = gasleft();
        RegistryVerdict v = reg.recordCanonical(k);
        console2.log("recordCanonical gas against a gas griefer (2 rehearsals)", g0 - gasleft());
        assertEq(uint256(v), uint256(RegistryVerdict.BLOCK_FAILED));
        // the registry still works for other pools afterwards
        assertEq(uint256(reg.recordCanonical(_pool(_normal(), false))), uint256(RegistryVerdict.PASS));
    }

    function test_H7_reentrantHook_cannotReenterRegistry() public {
        address h = _deployHook(type(H7_Reentrant).creationCode, abi.encode(PM), FLAGS_LOCK);
        PoolKey memory k = _pool(h, false);
        H7_Reentrant(h).setAttack(address(reg), abi.encodeCall(VerdictRegistry.recordCanonical, (k)), true);
        // the hook bubbles the registry's guard error => the rehearsal's remove reverts => BLOCK_LOCK, nothing stored twice
        RegistryVerdict v = reg.recordCanonical(k);
        assertEq(uint256(v), uint256(RegistryVerdict.BLOCK_LOCK));
        (, StoredVerdict memory r) = _latest(k);
        assertEq(r.blockNumber, block.number);
    }

    function test_record_revertsLoudlyOnTooLittleGas() public {
        PoolKey memory k = _pool(_normal(), false);
        vm.expectRevert();
        reg.recordCanonical{gas: 2_000_000}(k);
    }
}
