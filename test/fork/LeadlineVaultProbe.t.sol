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
import {VaultBase} from "./VaultBase.sol";

contract LeadlineVaultProbeTest is VaultBase {
    // ================================================================ limit 1: a hook that turns bad after entry



    /// @dev age-based charge: the entry rehearsal (age 0) is honest, the real aged position is not. The probe sees it.
    function test_L1_ageGatedHook_probeCatchesWhatEntryCannot() public {
        (LeadlineVaultHook v,) = _vaultWith(_probeCfg(2000, 2500, 100, 30));
        PoolKey memory k = _hookPool(type(H8_AgeGated).creationCode, abi.encode(PM, 1000, 50), FLAGS_AGE);
        uint256 idx = _enterIn(v, k, L); // admitted: rehearsal is add+remove in one block => honest
        (, bool q0,) = _state(v, idx);
        assertFalse(q0);

        vm.roll(block.number + 60); // the position is now older than the hook's 50-block threshold
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.ProbeStale.selector, 0)); // 60 > probeMaxAge 30
        v.deposit(1e17, type(uint256).max, type(uint256).max, bob);

        uint256 g0 = gasleft();
        vm.prank(eve); // anyone can probe
        Verdict verdict = v.probe(idx);
        console2.log("probe gas (1 position)", g0 - gasleft());
        assertEq(uint256(verdict), uint256(Verdict.BLOCK_FEE), "the aged position's real exit is charged");
        (uint64 lp, bool q,) = _state(v, idx);
        assertTrue(q, "quarantined");
        assertEq(lp, block.number);

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.Quarantined.selector, 0));
        v.deposit(1e17, type(uint256).max, type(uint256).max, bob); // new depositors are kept out

        _approve(v, k);
        vm.prank(curator);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.Quarantined.selector, 0));
        v.enter(k, TL, TU, L / 4, ""); // and no more money goes to that pool (or any pool) meanwhile
    }

    /// @dev the damage that can still happen is bounded by the first tranche times the hook's fee.
    function test_L1_lossBoundedByFirstTrancheTimesFee() public {
        (LeadlineVaultHook v,) = _vaultWith(_probeCfg(2000, 2500, 100, 30));
        PoolKey memory k = _hookPool(type(H8_AgeGated).creationCode, abi.encode(PM, 1000, 50), FLAGS_AGE);
        _enterIn(v, k, L);
        (uint256 b0, uint256 b1) = _bookOf(v, 0);
        vm.roll(block.number + 60);
        v.probe(0);
        uint256 before_ = _value(alice);
        uint256 s = v.shares().balanceOf(alice);
        vm.prank(alice);
        v.withdraw(s, 0, 0, alice);
        uint256 got = _value(alice) - before_;
        uint256 total = 2 * SEED;
        // the aged hook charges on exit: the withdrawal earmarked that slice (never taken silently); alice takes the fee knowingly
        (, uint256 tok,,,,,,) = v.positionAt(0);
        vm.prank(alice);
        v.claim(tok, alice, true);
        got = _value(alice) - before_;
        uint256 loss = total - got;
        console2.log("TVL / position / loss", total, b0 + b1, loss);
        assertApproxEqRel(loss, (b0 + b1) / 10, 0.01e18, "the fee really hit that slice (10%)");
        assertLe(loss * 10_000, total * 2000 * 1000 / 10_000 + total / 100, "loss <= first tranche (20%) x fee (10%)");
    }


    /// @dev an owner flips an exit fee on after entry (no proxy, no delegatecall): the probe sees it; flipping back heals.
    function test_L1_adminFlip_quarantinedThenHeals() public {
        (LeadlineVaultHook v,) = _vaultWith(_probeCfg(2000, 2500, 100, 30));
        address h = _deployHook(type(H9_AdminFlip).creationCode, abi.encode(PM, address(this)), FLAGS_FEE);
        PoolKey memory k = _pool(h, false);
        uint256 idx = _enterIn(v, k, L);
        assertEq(uint256(v.probe(idx)), uint256(Verdict.PASS));

        H9_AdminFlip(h).setFee(2000);
        vm.roll(block.number + 1);
        assertEq(uint256(v.probe(idx)), uint256(Verdict.BLOCK_FEE));
        (, bool q,) = _state(v, idx);
        assertTrue(q);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.Quarantined.selector, 0));
        v.deposit(1e17, type(uint256).max, type(uint256).max, bob);

        H9_AdminFlip(h).setFee(0);
        vm.roll(block.number + 1);
        assertEq(uint256(v.probe(idx)), uint256(Verdict.PASS));
        (, q,) = _state(v, idx);
        assertFalse(q, "a passing probe clears the quarantine");
        vm.prank(bob);
        v.deposit(1e17, type(uint256).max, type(uint256).max, bob);
    }

    function test_L1_timeBomb_afterTrigger_probeQuarantines() public {
        (LeadlineVaultHook v,) = _vaultWith(_probeCfg(2000, 2500, 100, 30));
        uint256 bomb = block.number + 20;
        PoolKey memory k = _hookPool(type(H4_TimeBomb).creationCode, abi.encode(PM, 500, bomb), FLAGS_FEE);
        uint256 idx = _enterIn(v, k, L);
        vm.roll(bomb + 1);
        assertEq(uint256(v.probe(idx)), uint256(Verdict.BLOCK_FEE));
        (, bool q,) = _state(v, idx);
        assertTrue(q);
    }

    function test_L1_healthyPosition_probePassesAndRefreshes() public {
        (LeadlineVaultHook v, PoolKey memory home2) = _vaultWith(_probeCfg(2000, 2500, 100, 30));
        uint256 idx = _enterIn(v, home2, L);
        vm.roll(block.number + 25);
        (uint64 lp0,,) = _state(v, idx);
        vm.prank(eve);
        assertEq(uint256(v.probe(idx)), uint256(Verdict.PASS));
        (uint64 lp1, bool q,) = _state(v, idx);
        assertGt(lp1, lp0);
        assertFalse(q);
        vm.roll(block.number + 25); // still within 30 of the probe, though 50 after entry
        vm.prank(bob);
        v.deposit(1e17, type(uint256).max, type(uint256).max, bob);
        vm.roll(block.number + 31);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.ProbeStale.selector, 0));
        v.deposit(1e17, type(uint256).max, type(uint256).max, bob);
        vm.expectRevert(LeadlineVaultHook.BadIndex.selector);
        v.probe(7);
    }

    /// @dev the probe's reference amounts are right at every position of the price relative to the range.
    function test_L1_probeReference_exactInAndOutOfRange() public {
        (LeadlineVaultHook v, PoolKey memory home2) = _vaultWith(_probeCfg(2500, 2500, 100, 1000));
        _approve(v, home2);
        vm.startPrank(curator);
        v.enter(home2, -1200, 1200, 1e20, ""); // in range
        v.enter(home2, 600, 1800, 1e20, ""); // above price: token0 only
        v.enter(home2, -1800, -600, 1e20, ""); // below price: token1 only
        vm.stopPrank();
        for (uint256 i; i < 3; i++) assertEq(uint256(v.probe(i)), uint256(Verdict.PASS), "at price 1");
        _swap(eve, home2, true, -int256(3e18)); // price moves down into the third range
        for (uint256 i; i < 3; i++) assertEq(uint256(v.probe(i)), uint256(Verdict.PASS), "after the price moved");
        _swap(eve, home2, false, -int256(9e18)); // and up through the second
        for (uint256 i; i < 3; i++) assertEq(uint256(v.probe(i)), uint256(Verdict.PASS), "after it moved up");
    }

    // ---------------------------------------------------------------- first tranche + probation
    function test_L1_firstTranche_thenSeasonedCap() public {
        (LeadlineVaultHook v, PoolKey memory home2) = _vaultWith(_probeCfg(1000, 2500, 100, 1000));
        _approve(v, home2);
        vm.prank(curator);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.CapExceeded.selector, 0));
        v.enter(home2, TL, TU, L, ""); // ~11.6% > first tranche 10%

        _enterIn(v, home2, 1.5e20); // ~8.7%: ok
        _approve(v, home2);
        vm.prank(curator);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.CapExceeded.selector, 0));
        v.enter(home2, TL, TU, 1e20, ""); // total ~14.5% > 10%, position not yet seasoned

        vm.roll(block.number + 99); // 1 block short of probation
        v.probe(0);
        _approve(v, home2);
        vm.prank(curator);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.CapExceeded.selector, 0));
        v.enter(home2, TL, TU, 1e20, ""); // probe was before probation ended => not seasoned

        vm.roll(block.number + 1);
        v.probe(0); // after probation ends, and it passes
        _enterIn(v, home2, 1e20); // seasoned: cap is now 25% => ok (~14.5%)
        _approve(v, home2);
        vm.prank(curator);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.CapExceeded.selector, 0));
        v.enter(home2, TL, TU, 2e20, ""); // ~14.5% + 11.6% > 25%
    }

    function test_L1_quarantinedPositionDoesNotSeason() public {
        (LeadlineVaultHook v,) = _vaultWith(_probeCfg(1000, 2500, 100, 1000));
        address h = _deployHook(type(H9_AdminFlip).creationCode, abi.encode(PM, address(this)), FLAGS_FEE);
        PoolKey memory k = _pool(h, false);
        _enterIn(v, k, 1.5e20);
        H9_AdminFlip(h).setFee(1000);
        vm.roll(block.number + 100);
        assertEq(uint256(v.probe(0)), uint256(Verdict.BLOCK_FEE));
        H9_AdminFlip(h).setFee(0);
        // quarantined until a passing probe; even then it needs a probe AFTER probation => fresh probe now clears it
        vm.roll(block.number + 1);
        assertEq(uint256(v.probe(0)), uint256(Verdict.PASS));
        _enterIn(v, k, 1e20); // seasoned (probe passed after probation): larger cap applies
    }

}
