// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";

import {VaultBase} from "./VaultBase.sol";
import {LeadlineVaultHook} from "../../src/vault/LeadlineVaultHook.sol";
import {H5_HookProxy, H5_HookImpl} from "../mocks/hooks/hostile/H5_UpgradeableHook.sol";
import {H13_ImmutableDelegate, H13_Lib} from "../mocks/hooks/hostile/H13_ImmutableDelegate.sol";
import {Tier} from "../../src/types/Inspection.sol";
import {H11_PartialAware} from "../mocks/hooks/hostile/H11_PartialAware.sol";

/// @notice Limit 3 + limit 12 (tasks 31, 40): the REAL deposit and withdrawal amounts are measured against a
/// same-instant reference, so a hook that is honest to the entry-sized rehearsal (or to the curator's address) but
/// charges the real partial operation is caught at the moment it happens.
contract LeadlineVaultPostTest is VaultBase {
    uint160 constant FLAGS_BOTH = Hooks.AFTER_ADD_LIQUIDITY_FLAG | Hooks.AFTER_ADD_LIQUIDITY_RETURNS_DELTA_FLAG
        | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG;

    function _setup(uint256 addBps, uint256 removeBps, address friend)
        internal
        returns (LeadlineVaultHook v, uint256 tok)
    {
        PoolKey memory home2;
        (v, home2) = _vaultWith(_probeCfg(2000, 2500, 100, 1000));
        _enterIn(v, home2, L);
        address h = _deployHook(
            type(H11_PartialAware).creationCode, abi.encode(PM, L, addBps, removeBps, friend), FLAGS_BOTH
        );
        _enterIn(v, _pool(h, false), L); // entry is full size: rehearsal and real mint see no charge
        (, tok,,,,,,) = v.positionAt(1);
    }

    function test_L3_partialDeposit_chargedByHook_reverts() public {
        (LeadlineVaultHook v,) = _setup(500, 0, address(0xF00D));
        vm.prank(bob, bob);
        vm.expectRevert(LeadlineVaultHook.Haircut.selector);
        v.deposit(5e17, type(uint256).max, type(uint256).max, bob);
        assertEq(v.shares().balanceOf(bob), 0, "no shares minted for a deposit that was overcharged");
    }

    function test_L3_partialWithdraw_chargedByHook_isEarmarked() public {
        (LeadlineVaultHook v, uint256 tok) = _setup(0, 500, address(0xF00D));
        vm.prank(bob, bob);
        v.deposit(5e17, type(uint256).max, type(uint256).max, bob);
        uint256 s = v.shares().balanceOf(bob);
        vm.prank(bob, bob);
        v.withdraw(s / 2, 0, 0, bob); // partial: below smallBelow, so the hook charges 5%
        assertGt(v.claims(tok, bob), 0, "the charged partial slice was earmarked, not silently taken");
    }

    function test_L3_hookThatChargesNothing_depositAndWithdrawStillWork() public {
        (LeadlineVaultHook v,) = _setup(0, 0, address(0xF00D));
        vm.startPrank(bob, bob);
        v.deposit(5e17, type(uint256).max, type(uint256).max, bob);
        v.withdraw(v.shares().balanceOf(bob), 0, 0, bob);
        vm.stopPrank();
    }

    // ---- limit 12: the hook is honest only to a known tx.origin
    function test_L12_originAwareHook_honestToCurator_caughtForDepositor() public {
        (LeadlineVaultHook v, uint256 tok) = _setup(0, 500, tx.origin); // friend = the origin of every curator/probe call
        // the curator-side checks all pass: the hook sees its friend
        v.probe(1);
        // a depositor whose origin is someone else gets charged: caught at withdraw time
        vm.prank(bob, bob);
        v.deposit(5e17, type(uint256).max, type(uint256).max, bob);
        uint256 s = v.shares().balanceOf(bob);
        vm.prank(bob, bob);
        v.withdraw(s, 0, 0, bob);
        assertGt(v.claims(tok, bob), 0, "charged for a stranger origin -> earmarked, never silently taken");
        vm.prank(bob, bob);
        vm.expectRevert(LeadlineVaultHook.Haircut.selector);
        v.claim(tok, bob, false);
    }

    // ---- limit 4 (task 32): the curator can only choose amounts/timing inside the owner's allowlist
    function test_L4_unapprovedPool_cannotBeEntered_ownerApprovalRequired() public {
        PoolKey memory home2;
        LeadlineVaultHook v;
        (v, home2) = _vaultWith(_probeCfg(2000, 2500, 100, 1000));
        address h = _deployHook(type(H11_PartialAware).creationCode, abi.encode(PM, L, 0, 0, address(1)), FLAGS_BOTH);
        PoolKey memory k = _pool(h, false);
        vm.prank(curator);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.PoolNotApproved.selector, k.toId()));
        v.enter(k, TL, TU, L, "");
        vm.prank(curator);
        vm.expectRevert(LeadlineVaultHook.NotOwner.selector);
        v.setPoolApproved(k.toId(), true); // the curator cannot approve its own pick
        vm.prank(owner_);
        v.setPoolApproved(k.toId(), true);
        vm.prank(curator);
        v.enter(k, TL, TU, L, ""); // inside the allowlist it works
        vm.prank(owner_);
        v.setPoolApproved(k.toId(), false);
        vm.prank(curator);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.PoolNotApproved.selector, k.toId()));
        v.enter(k, TL, TU, L, ""); // revoked: no more money goes in
        _enterIn(v, home2, L / 4); // the vault's own pool never needs approval
    }

    // ---- limit 9 (task 37): a safe hook that delegates to an immutable library is T3 by bytecode; the owner can accept it
    function test_L9_ownerCanAcceptBareDelegatecall_butNeverAProxy() public {
        PoolKey memory home2;
        LeadlineVaultHook v;
        (v, home2) = _vaultWith(_probeCfg(2000, 2500, 100, 1000));
        H13_Lib lib = new H13_Lib();
        address h = _deployHook(
            type(H13_ImmutableDelegate).creationCode, abi.encode(PM, address(lib)), Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG
        );
        PoolKey memory k = _pool(h, false);
        _approve(v, k);
        vm.prank(curator);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.TierNotAdmitted.selector, Tier.T3));
        v.enter(k, TL, TU, L / 4, ""); // wrongly blocked by default (the safe side)

        vm.prank(curator);
        vm.expectRevert(LeadlineVaultHook.NotOwner.selector);
        v.setDelegateOk(k.toId(), true); // the curator cannot override
        vm.prank(owner_);
        v.setDelegateOk(k.toId(), true);
        vm.prank(curator);
        v.enter(k, TL, TU, L / 4, ""); // owner accepted it: rehearsal passes, enters

        // a real proxy (EIP-1967 slot) is never overridable
        H5_HookImpl impl = new H5_HookImpl(PM, 0);
        address p = _deployHook(
            type(H5_HookProxy).creationCode, abi.encode(address(impl), address(this)), Hooks.AFTER_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG
        );
        PoolKey memory pk = _pool(p, false);
        _approve(v, pk);
        vm.prank(owner_);
        v.setDelegateOk(pk.toId(), true);
        vm.roll(block.number + 1);
        vm.prank(curator);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.TierNotAdmitted.selector, Tier.T3));
        v.enter(pk, TL, TU, L / 4, "");
    }
}
