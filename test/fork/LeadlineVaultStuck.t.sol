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

contract LeadlineVaultStuckTest is VaultBase {
    // ================================================================ limit 2: one stuck position must not block withdrawals
    /// @dev vault with a normal position and a position whose hook owner can lock exits; bob deposits pro rata.
    function _stuckSetup() internal returns (LeadlineVaultHook v, H10_LockSwitch sw, uint256 swToken, uint256 bobStartValue) {
        PoolKey memory home2;
        (v, home2) = _vaultWith(_probeCfg(2000, 2500, 100, 1000));
        _enterIn(v, home2, L);
        address h = _deployHook(type(H10_LockSwitch).creationCode, abi.encode(PM, address(this)), FLAGS_LOCK);
        sw = H10_LockSwitch(h);
        PoolKey memory k = _pool(h, false);
        _enterIn(v, k, L);
        (, swToken,,,,,,) = v.positionAt(1);
        bobStartValue = _value(bob);
        vm.prank(bob);
        v.deposit(5e17, type(uint256).max, type(uint256).max, bob);
    }


    function test_L2_blockedSlice_withdrawStillPays_claimRedeemsLater() public {
        (LeadlineVaultHook v, H10_LockSwitch sw, uint256 swToken, uint256 bobStart) = _stuckSetup();
        sw.setLocked(true);
        uint256[] memory before_ = _effPerShare(v);
        uint256 bobShares = v.shares().balanceOf(bob);

        vm.prank(bob);
        (uint256 o0, uint256 o1) = v.withdraw(bobShares, 0, 0, bob); // used to revert: the stuck position blocked everyone
        assertGt(o0, 0);
        assertGt(o1, 0);
        uint256 dl = v.claims(swToken, bob);
        assertGt(dl, 0, "bob holds a claim on the blocked slice");
        (,,,,,,, uint128 em) = v.positionAt(1);
        assertEq(em, dl, "earmarked == sum of claims");
        assertLt(_value(bob), bobStart, "bob has not been paid the blocked slice yet");

        uint256[] memory after_ = _effPerShare(v);
        for (uint256 i; i < before_.length; i++) assertGe(after_[i], before_[i], "earmarking diluted the remaining holders");

        vm.prank(bob);
        vm.expectRevert(); // still locked: the claim waits
        v.claim(swToken, bob, false);
        assertEq(v.claims(swToken, bob), dl, "failed claim keeps the claim");

        sw.setLocked(false);
        vm.prank(bob);
        v.claim(swToken, bob, false);
        assertEq(v.claims(swToken, bob), 0);
        (,,,,,,, em) = v.positionAt(1);
        assertEq(em, 0);
        assertLe(_value(bob), bobStart, "never more than he put in");
        assertGe(_value(bob) + 20, bobStart, "gets everything back (rounding only)");
        vm.prank(bob);
        vm.expectRevert(LeadlineVaultHook.NothingToClaim.selector);
        v.claim(swToken, bob, false);
    }

    /// @dev a second leaver after an earmark exists must be sized on EFFECTIVE liquidity (no double counting).
    function test_L2_secondLeaverAfterEarmark_isSizedOnEffectiveLiquidity() public {
        (LeadlineVaultHook v, H10_LockSwitch sw, uint256 swToken,) = _stuckSetup();
        sw.setLocked(true);
        uint256 half = v.shares().balanceOf(alice) / 2; // read first: a prank is consumed by the next call
        vm.prank(alice);
        v.withdraw(half, 0, 0, alice); // first leaver: earmarks half of her slice
        (,, uint128 liq,,,,, uint128 em1) = v.positionAt(1);
        assertEq(em1, v.claims(swToken, alice));
        uint256 supply = v.shares().totalSupply();
        uint256 bobShares = v.shares().balanceOf(bob);
        uint256 expectedBob = ((uint256(liq) - em1) * bobShares) / supply; // effective liquidity, not the raw liquidity
        uint256[] memory before_ = _effPerShare(v);
        vm.prank(bob);
        v.withdraw(bobShares, 0, 0, bob); // second leaver
        assertEq(v.claims(swToken, bob), expectedBob, "bob's claim is his share of EFFECTIVE liquidity");
        (,,,,,,, uint128 em2) = v.positionAt(1);
        assertEq(em2, em1 + expectedBob, "earmarks add up, no double counting");
        uint256[] memory after_ = _effPerShare(v);
        for (uint256 i; i < before_.length; i++) assertGe(after_[i], before_[i], "the remaining holder was diluted");
    }

    function test_L2_allPositionsBlocked_withdrawGivesIdleAndClaims() public {
        (LeadlineVaultHook v, H10_LockSwitch sw,,) = _stuckSetup();
        sw.setLocked(true);
        // block the home position too: owner can't, so use a vault whose only position is the switch pool
        (LeadlineVaultHook v2,) = _vaultWith(_probeCfg(2000, 2500, 100, 1000));
        address h = _deployHook(type(H10_LockSwitch).creationCode, abi.encode(PM, address(this)), FLAGS_LOCK);
        PoolKey memory k = _pool(h, false);
        _enterIn(v2, k, L);
        H10_LockSwitch(h).setLocked(true);
        uint256 aliceShares = v2.shares().balanceOf(alice);
        vm.prank(alice);
        (uint256 o0, uint256 o1) = v2.withdraw(aliceShares, 0, 0, alice);
        assertGt(o0 + o1, 0, "idle part is paid");
        (, uint256 tokenId,,,,,,) = v2.positionAt(0);
        assertGt(v2.claims(tokenId, alice), 0);
        v;
        assertEq(v2.shares().totalSupply(), 0, "all shares burned");
    }

    function test_L2_haircutHook_isEarmarkedNotSilentlyCharged() public {
        PoolKey memory home2;
        LeadlineVaultHook v;
        (v, home2) = _vaultWith(_probeCfg(2000, 2500, 100, 1000));
        _enterIn(v, home2, L);
        address h = _deployHook(type(H9_AdminFlip).creationCode, abi.encode(PM, address(this)), FLAGS_FEE);
        _enterIn(v, _pool(h, false), L);
        (, uint256 tok,,,,,,) = v.positionAt(1);
        uint256 bobStart = _value(bob);
        vm.prank(bob);
        v.deposit(5e17, type(uint256).max, type(uint256).max, bob);

        H9_AdminFlip(h).setFee(2000); // 20% exit fee switched on, nobody probed yet
        uint256 s = v.shares().balanceOf(bob);
        vm.prank(bob);
        v.withdraw(s, 0, 0, bob);
        uint256 dl = v.claims(tok, bob);
        assertGt(dl, 0, "the charged slice was earmarked instead of paid at a 20% haircut");

        vm.prank(bob);
        vm.expectRevert(LeadlineVaultHook.Haircut.selector);
        v.claim(tok, bob, false); // refuses to take the fee silently
        // ...but the leaver can choose to take it: what the claim pays with the fee on is 80% of what it pays without
        uint256 snap = vm.snapshotState();
        uint256 b0 = _value(bob);
        vm.prank(bob);
        v.claim(tok, bob, true);
        uint256 withFee = _value(bob) - b0;
        vm.revertToState(snap);
        snap = vm.snapshotState();
        H9_AdminFlip(h).setFee(0);
        b0 = _value(bob);
        vm.prank(bob);
        v.claim(tok, bob, false);
        uint256 noFee = _value(bob) - b0;
        vm.revertToState(snap);
        assertGt(withFee, 0);
        assertApproxEqRel(withFee, (noFee * 8000) / 10_000, 0.001e18, "accepting takes exactly the fee, knowingly");

        H9_AdminFlip(h).setFee(0);
        vm.prank(bob);
        v.claim(tok, bob, false);
        assertApproxEqAbs(_value(bob), bobStart, 20, "made whole once the hook stopped charging");
    }

    function _griefedWithdraw(H6_GasGriefer.Mode mode) internal {
        PoolKey memory home2;
        LeadlineVaultHook v;
        (v, home2) = _vaultWith(_probeCfg(2000, 2500, 100, 1000));
        _enterIn(v, home2, L);
        address h = _deployHook(
            type(H6_GasGriefer).creationCode,
            abi.encode(PM, mode),
            Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG
        );
        _enterIn(v, _pool(h, false), L);
        (, uint256 tok,,,,,,) = v.positionAt(1);
        vm.prank(bob);
        v.deposit(5e17, type(uint256).max, type(uint256).max, bob);
        H6_GasGriefer(h).arm();
        uint256 s = v.shares().balanceOf(bob);
        uint256 g0 = gasleft();
        vm.prank(bob);
        v.withdraw(s, 0, 0, bob);
        uint256 used = g0 - gasleft();
        console2.log("withdraw gas with a griefing position", used);
        assertGt(v.claims(tok, bob), 0, "earmarked, not reverted");
        // a griefing position burns its cap twice (fee sweep, then the exit slice); both are isolated and capped
        assertLt(used, 2 * 2_000_000 + 1_000_000, "bounded: two gas-capped slices plus the normal work");
    }

    function test_L2_gasBurner_isolated() public {
        _griefedWithdraw(H6_GasGriefer.Mode.REMOVE_BURN_ALL_GAS);
    }

    function test_L2_returndataBomb_isolated() public {
        _griefedWithdraw(H6_GasGriefer.Mode.REMOVE_RETURNDATA_BOMB);
    }

    function test_L2_depositAfterEarmark_usesEffectiveLiquidity() public {
        (LeadlineVaultHook v, H10_LockSwitch sw, uint256 swToken,) = _stuckSetup();
        sw.setLocked(true);
        uint256 s = v.shares().balanceOf(bob);
        vm.prank(bob);
        v.withdraw(s, 0, 0, bob);
        sw.setLocked(false);
        uint256[] memory ps = _effPerShare(v);
        vm.prank(eve);
        v.deposit(3e17, type(uint256).max, type(uint256).max, eve);
        uint256[] memory pa = _effPerShare(v);
        for (uint256 i; i < ps.length; i++) assertGe(pa[i], ps[i], "deposit diluted holders after an earmark");
        (,,,,,,, uint128 em) = v.positionAt(1);
        assertEq(em, v.claims(swToken, bob), "eve's deposit did not touch the earmark");
    }

    function test_L2_exit_keepsNftWhileEarmarked_burnsAfterClaims() public {
        (LeadlineVaultHook v, H10_LockSwitch sw, uint256 swToken,) = _stuckSetup();
        sw.setLocked(true);
        uint256 s = v.shares().balanceOf(bob);
        vm.prank(bob);
        v.withdraw(s, 0, 0, bob);
        sw.setLocked(false);
        assertEq(v.positionCount(), 2);
        vm.prank(curator);
        v.exit(1); // exits the effective liquidity only
        assertEq(v.positionCount(), 2, "NFT stays while a claim exists");
        (,, uint128 liq,,,,, uint128 em) = v.positionAt(1);
        assertEq(liq, em, "only the earmarked liquidity is left");
        vm.prank(bob);
        v.claim(swToken, bob, false);
        vm.prank(curator);
        v.exit(1); // nothing earmarked now: burns and removes
        assertEq(v.positionCount(), 1);
    }

    function test_L2_access_and_gas() public {
        (LeadlineVaultHook v,,,) = _stuckSetup();
        vm.expectRevert(LeadlineVaultHook.NotSelf.selector);
        v.slice(2, 0, 1);
        vm.prank(eve);
        vm.expectRevert(LeadlineVaultHook.NothingToClaim.selector);
        v.claim(1, eve, false);
        uint256 s = v.shares().balanceOf(bob);
        vm.prank(bob);
        vm.expectRevert(); // InsufficientGas: never "blocked" just because the caller was stingy
        v.withdraw{gas: 1_500_000}(s, 0, 0, bob);
    }

    /// forge-config: default.fuzz.runs = 24
    function testFuzz_L2_withdrawWithBlockedPosition_conserves(uint256 depositShares, uint256 withdrawFraction) public {
        (LeadlineVaultHook v, H10_LockSwitch sw, uint256 swToken,) = _stuckSetup();
        depositShares = bound(depositShares, 1e12, 2e18);
        vm.prank(eve);
        v.deposit(depositShares, type(uint256).max, type(uint256).max, eve);
        uint256 eveShares = v.shares().balanceOf(eve);
        sw.setLocked(true);
        uint256 w = bound(withdrawFraction, 1, eveShares);
        uint256[] memory before_ = _effPerShare(v);
        vm.prank(eve);
        v.withdraw(w, 0, 0, eve);
        uint256[] memory after_ = _effPerShare(v);
        for (uint256 i; i < before_.length; i++) assertGe(after_[i], before_[i], "dilution");
        (,,,,,,, uint128 em) = v.positionAt(1);
        assertEq(em, v.claims(swToken, eve) + v.claims(swToken, bob), "earmarked == sum of claims");
    }

}
