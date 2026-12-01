// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

import {VaultBase} from "./VaultBase.sol";
import {LeadlineVaultHook} from "../../src/vault/LeadlineVaultHook.sol";
import {Verdict} from "../../src/types/ExitReport.sol";
import {H2_LockerAware} from "../mocks/hooks/hostile/H2_LockerAware.sol";
import {H14_GasAware} from "../mocks/hooks/hostile/H14_GasAware.sol";

/// @notice Phase 6, task 24 + task 12: hostile hooks that try to tell the vault's rehearsal from the vault's real move.
contract LeadlineVaultAdversarialTest is VaultBase {
    // ---- task 24: H2 LockerAware against the vault's own re-rehearsal
    function test_T24_H2_whitelistingThePublicSimulator_doesNotHelp_gateBlocks() public {
        (LeadlineVaultHook v,) = _vaultWith(_probeCfg(2000, 2500, 100, 1000));
        address h = _deployHook(type(H2_LockerAware).creationCode, abi.encode(PM, 500, address(0x5151)), FLAGS_FEE);
        PoolKey memory k = _pool(h, false);
        _approve(v, k);
        vm.prank(curator);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.ExitUnsafe.selector, Verdict.BLOCK_FEE));
        v.enter(k, TL, TU, L / 4, ""); // the vault rehearses AS ITSELF: the hook's whitelist of someone else does not apply
    }

    function test_T24_H2_honestToTheVault_isHonestToItsRealMoves_too() public {
        (LeadlineVaultHook v, PoolKey memory home2) = _vaultWith(_probeCfg(2000, 2500, 100, 1000));
        _enterIn(v, home2, L);
        // the only actor this hook is honest to is the vault itself: its rehearsal AND its real moves are the same actor
        address h = _deployHook(type(H2_LockerAware).creationCode, abi.encode(PM, 500, address(v)), FLAGS_FEE);
        _enterIn(v, _pool(h, false), L);
        uint256 start = _value(bob);
        vm.prank(bob, bob);
        v.deposit(5e17, type(uint256).max, type(uint256).max, bob);
        uint256 sh = v.shares().balanceOf(bob);
        vm.prank(bob, bob);
        v.withdraw(sh, 0, 0, bob);
        assertApproxEqAbs(_value(bob), start, 40, "no charge anywhere: a hook honest to the vault is honest to depositors' moves");
    }

    // ---- task 12: a hook that tells capped from uncapped calls by gasleft()
    function test_T12_gasAwareHook_cannotChargeTheCuratorsExit() public {
        (LeadlineVaultHook v, PoolKey memory home2) = _vaultWith(_probeCfg(2000, 2500, 100, 1000));
        _enterIn(v, home2, L);
        address h = _deployHook(type(H14_GasAware).creationCode, abi.encode(PM, 1000, 2_000_000), FLAGS_FEE);
        uint256 idx = _enterIn(v, _pool(h, false), L); // rehearsal is capped: the hook is honest, entry passes
        (,,, uint256 book0, uint256 book1,,,) = v.positionAt(idx);
        vm.prank(curator);
        (uint256 o0, uint256 o1) = v.exit(idx);
        assertApproxEqAbs(o0, book0, 1e12, "exit pays the full amount (token0)");
        assertApproxEqAbs(o1, book1, 1e12, "exit pays the full amount (token1)");
    }
}
