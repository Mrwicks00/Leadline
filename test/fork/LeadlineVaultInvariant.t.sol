// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {CommonBase} from "forge-std/Base.sol";
import {StdCheats} from "forge-std/StdCheats.sol";
import {StdUtils} from "forge-std/StdUtils.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";
import {ERC20} from "solmate/src/tokens/ERC20.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";

import {VaultBase} from "./VaultBase.sol";
import {LeadlineVaultHook} from "../../src/vault/LeadlineVaultHook.sol";
import {NormalHook} from "../mocks/hooks/NormalHook.sol";

/// @notice Random sequences of deposits, withdrawals, curator entries and exits. Handler calls that revert (rate limit,
/// cap, nothing to exit) are expected and ignored; the invariants must hold after every sequence.
contract VaultHandler is CommonBase, StdCheats, StdUtils {
    LeadlineVaultHook public vault;
    ERC20 public t0;
    ERC20 public t1;
    PoolKey internal target;
    address public curator;
    address[3] public users;
    uint256[3] public paidIn; // per user: tokens (both, valued 1:1 at price 1) paid in, incl. alice's seed
    uint256[3] public paidOut; // per user: tokens received
    uint256 public ops;

    constructor(LeadlineVaultHook v, ERC20 a, ERC20 b, PoolKey memory t, address c, address[3] memory u, uint256 seeded) {
        vault = v;
        t0 = a;
        t1 = b;
        target = t;
        curator = c;
        users = u;
        paidIn[0] = seeded; // users[0] is alice, who made the seed deposit
    }

    function _held(address who) internal view returns (uint256) {
        return t0.balanceOf(who) + t1.balanceOf(who);
    }

    function deposit(uint256 who, uint256 shares) external {
        address u = users[who % 3];
        shares = bound(shares, 1e15, 1e18);
        uint256 before_ = _held(u);
        vm.prank(u, u);
        try vault.deposit(shares, type(uint256).max, type(uint256).max, u) {
            paidIn[who % 3] += before_ - _held(u);
            ops++;
        } catch {}
    }

    function withdraw(uint256 who, uint256 frac) external {
        address u = users[who % 3];
        uint256 bal = vault.shares().balanceOf(u);
        if (bal == 0) return;
        uint256 amt = bound(frac, 1, bal);
        uint256 before_ = _held(u);
        vm.prank(u, u);
        try vault.withdraw(amt, 0, 0, u) {
            paidOut[who % 3] += _held(u) - before_;
            ops++;
        } catch {}
    }

    function enter(uint256 liq) external {
        liq = bound(liq, 1e18, 5e19);
        vm.roll(block.number + 3);
        vm.prank(curator);
        try vault.enter(target, -1200, 1200, uint128(liq), "") {
            ops++;
        } catch {}
    }

    function exit(uint256 idx) external {
        uint256 n = vault.positionCount();
        if (n == 0) return;
        vm.prank(curator);
        try vault.exit(idx % n) {
            ops++;
        } catch {}
    }
}

contract LeadlineVaultInvariantTest is StdInvariant, VaultBase {
    using PoolIdLibrary for PoolKey;

    VaultHandler handler;
    LeadlineVaultHook v;
    PoolKey home2;
    PoolKey target;
    uint256 startCurator;

    function setUp() public override {
        super.setUp();
        (v, home2) = _vaultWith(_probeCfg(2500, 2500, 100, 100_000));
        address h = _deployHook(type(NormalHook).creationCode, abi.encode(PM), FLAGS_NORMAL);
        target = _pool(h, false);
        _approve(v, target);
        address[3] memory us = [alice, bob, eve];
        uint256 seeded = 2 * SEED; // alice's seed in `_vaultWith`
        handler = new VaultHandler(v, tokenA, tokenB, target, curator, us, seeded);
        targetContract(address(handler));
        bytes4[] memory sel = new bytes4[](4);
        sel[0] = VaultHandler.deposit.selector;
        sel[1] = VaultHandler.withdraw.selector;
        sel[2] = VaultHandler.enter.selector;
        sel[3] = VaultHandler.exit.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: sel}));
    }

    /// @dev No user takes out more than they put in (no swaps here, so no fees): no value is created for anyone, and
    /// nobody is paid with another holder's money.
    function invariant_noUserTakesMoreThanTheyPutIn() public view {
        for (uint256 i; i < 3; i++) {
            assertLe(handler.paidOut(i), handler.paidIn(i) + handler.ops() * 4, "user out <= user in");
        }
    }

    /// @dev The curator and owner never hold anything: curator calls can't move funds outside the vault's positions.
    /// forge-config: default.invariant.runs = 12
    /// forge-config: default.invariant.depth = 12
    function invariant_curatorAndOwnerHoldNothing() public view {
        assertEq(tokenA.balanceOf(curator) + tokenB.balanceOf(curator), 0);
        assertEq(tokenA.balanceOf(owner_) + tokenB.balanceOf(owner_), 0);
    }

    /// @dev Gate unbypassable: every position is in the vault's own pool or an owner-approved pool.
    /// forge-config: default.invariant.runs = 12
    /// forge-config: default.invariant.depth = 12
    function invariant_everyPositionIsInApprovedPool() public view {
        uint256 n = v.positionCount();
        for (uint256 i; i < n; i++) {
            (PoolId id,,,,,,,) = v.positionAt(i);
            assertTrue(PoolId.unwrap(id) == PoolId.unwrap(home2.toId()) || v.approvedPool(id), "approved or home");
        }
    }

    /// @dev Share accounting: supply is exactly what the holders hold, and everyone can leave: redeeming every holder's
    /// shares succeeds, hands out no more than the vault holds, and leaves nothing but dust.
    /// forge-config: default.invariant.runs = 12
    /// forge-config: default.invariant.depth = 12
    function invariant_sharesAddUp_andEveryoneCanLeave() public {
        address[4] memory holders = [alice, bob, eve, address(0)];
        uint256 sum = shares_(alice) + shares_(bob) + shares_(eve);
        assertEq(v.shares().totalSupply(), sum, "supply == sum of holders");
        uint256 snap = vm.snapshotState();
        for (uint256 i; i < 3; i++) {
            uint256 s = shares_(holders[i]);
            if (s == 0) continue;
            vm.prank(holders[i], holders[i]);
            v.withdraw(s, 0, 0, holders[i]);
        }
        (uint256 i0, uint256 i1) = v.idleBalances();
        assertLe(i0 + i1, 1e6, "only rounding dust left behind");
        vm.revertToState(snap);
    }

    function shares_(address a) internal view returns (uint256) {
        return v.shares().balanceOf(a);
    }
}
