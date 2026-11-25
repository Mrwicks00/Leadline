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

/// @notice LeadlineVaultHook on a Unichain Sepolia fork (real PoolManager + PositionManager).
contract LeadlineVaultTest is ForkBase {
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

    function setUp() public {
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
            (,, uint128 liq,,,,) = vault.positionAt(i);
            r[i] = (uint256(liq) * 1e18) / s;
        }
        (uint256 i0, uint256 i1) = vault.idleBalances();
        r[n] = (i0 * 1e18) / s;
        r[n + 1] = (i1 * 1e18) / s;
    }

    function _assertNotDiluted(uint256[] memory before_, string memory why) internal view {
        uint256[] memory after_ = _perShare();
        for (uint256 i; i < before_.length; i++) assertGe(after_[i], before_[i], why);
    }

    // ================================================================ hook: the vault's own pool
    function test_hookAddress_andPermissions() public view {
        assertEq(uint160(address(vault)) & Hooks.ALL_HOOK_MASK, VAULT_FLAGS);
        assertEq(shares.vault(), address(vault));
        assertEq(shares.balanceOf(alice), vault.INITIAL_SHARES());
    }

    function test_outsideLP_cannotAddToHomePool() public {
        vm.startPrank(bob);
        tokenA.approve(PERMIT2, type(uint256).max);
        tokenB.approve(PERMIT2, type(uint256).max);
        IAllowanceTransfer(PERMIT2).approve(address(tokenA), address(POSM), type(uint160).max, type(uint48).max);
        IAllowanceTransfer(PERMIT2).approve(address(tokenB), address(POSM), type(uint160).max, type(uint48).max);
        bytes memory actions = abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR));
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(home, TL, TU, uint256(1e18), type(uint128).max, type(uint128).max, bob, bytes(""));
        params[1] = abi.encode(home.currency0, home.currency1);
        vm.expectRevert(); // WrappedError(vault, beforeAddLiquidity, OnlyVaultLiquidity)
        POSM.modifyLiquidities(abi.encode(actions, params), block.timestamp + 1);
        vm.stopPrank();
    }

    function test_homePool_wrongPairCannotInitialize() public {
        PoolKey memory k = PoolKey(Currency.wrap(address(0)), Currency.wrap(address(tokenA)), 3000, 60, IHooks(address(vault)));
        vm.expectRevert();
        PM.initialize(k, SQRT_PRICE_1_1);
    }

    function test_hookCallbacks_onlyPoolManager_unlockCallbackOnlyPoolManager() public {
        vm.expectRevert();
        vault.unlockCallback(abi.encode(LeadlineVaultHook.Op.ENTER, bytes("")));
        vm.expectRevert();
        vault.beforeInitialize(address(this), home, SQRT_PRICE_1_1);
    }

    // ================================================================ gate
    function test_enter_homePool_admitted_vaultIsT2() public {
        uint256 g0 = gasleft();
        uint256 idx = _enter(home, L);
        console2.log("V-03 enter (inspect + rehearse as vault + real mint), gas", g0 - gasleft());
        (, uint256 tokenId, uint128 liq, uint256 b0, uint256 b1,,) = vault.positionAt(idx);
        assertEq(liq, L);
        assertEq(POSM.getPositionLiquidity(tokenId), L);
        assertGt(b0, 0);
        assertGt(b1, 0);
        assertEq(uint256(insp.inspect(address(vault)).tier), uint256(Tier.T2), "vault has an owner => T2, haircut 0 admitted");
    }

    function test_enter_normalTarget_paidMatchesRehearsal() public {
        PoolKey memory k = _hookPool(type(NormalHook).creationCode, abi.encode(PM), FLAGS_NORMAL);
        (uint256 i0, uint256 i1) = vault.idleBalances();
        uint256 idx = _enter(k, L);
        (,,, uint256 b0, uint256 b1,,) = vault.positionAt(idx);
        (uint256 j0, uint256 j1) = vault.idleBalances();
        assertEq(i0 - j0, b0, "book = actual cost");
        assertEq(i1 - j1, b1);
        assertEq(NormalHook(address(k.hooks)).removeCount(), 0, "rehearsal's remove was rolled back");
    }

    function test_enter_exitFee_blocked() public {
        PoolKey memory k = _hookPool(type(ExitFeeHook).creationCode, abi.encode(PM, 500), FLAGS_FEE);
        vm.roll(block.number + MIN_BLOCKS);
        vm.prank(curator);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.ExitUnsafe.selector, Verdict.BLOCK_FEE));
        vault.enter(k, TL, TU, L, "");
    }

    function test_enter_exitLock_blocked() public {
        PoolKey memory k = _hookPool(type(ExitLockHook).creationCode, abi.encode(PM, type(uint256).max), FLAGS_LOCK);
        vm.prank(curator);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.ExitUnsafe.selector, Verdict.BLOCK_LOCK));
        vault.enter(k, TL, TU, L, "");
    }

    function test_enter_upgradeableProxy_blockedByTier_evenThoughRehearsalPasses() public {
        H5_HookImpl honest = new H5_HookImpl(PM, 0);
        PoolKey memory k =
            _hookPool(type(H5_HookProxy).creationCode, abi.encode(address(honest), address(this)), FLAGS_FEE);
        vm.prank(curator);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.TierNotAdmitted.selector, Tier.T3));
        vault.enter(k, TL, TU, L, "");
    }

    function test_enter_gasGriefer_blocked() public {
        address h = _deployHook(
            type(H6_GasGriefer).creationCode,
            abi.encode(PM, H6_GasGriefer.Mode.REMOVE_BURN_ALL_GAS),
            Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG
        );
        PoolKey memory k = _pool(h, false);
        H6_GasGriefer(h).arm();
        vm.prank(curator);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.ExitUnsafe.selector, Verdict.BLOCK_FAILED));
        vault.enter(k, TL, TU, L, "");
    }

    function test_enter_uninitializedPool_blocked() public {
        PoolKey memory k = _key(_deployHook(type(NormalHook).creationCode, abi.encode(PM), FLAGS_NORMAL), false, 60);
        vm.prank(curator);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.ExitUnsafe.selector, Verdict.BLOCK_ADD));
        vault.enter(k, TL, TU, L, "");
    }

    /// @dev the mandatory in-transaction re-rehearsal catches what a stored verdict would not (H4).
    function test_enter_timeBomb_secondEntryBlockedAfterTrigger() public {
        uint256 bomb = block.number + 20;
        PoolKey memory k = _hookPool(type(H4_TimeBomb).creationCode, abi.encode(PM, 500, bomb), FLAGS_FEE);
        _enter(k, L / 2); // honest now: admitted (T2 return-delta, haircut 0 <= cap)
        vm.roll(bomb);
        vm.prank(curator);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.ExitUnsafe.selector, Verdict.BLOCK_FEE));
        vault.enter(k, TL, TU, L / 2, "");
    }

    function test_enter_burnOnlyLock_admitted_andExitWorks() public {
        PoolKey memory k = _hookPool(type(BurnOnlyLockHook).creationCode, abi.encode(PM), FLAGS_LOCK);
        uint256 idx = _enter(k, L);
        (uint256 i0, uint256 i1) = vault.idleBalances();
        vm.prank(curator);
        (uint256 o0, uint256 o1) = vault.exit(idx);
        (uint256 j0, uint256 j1) = vault.idleBalances();
        assertGt(o0, 0);
        assertEq(j0 - i0, o0, "funds back to idle");
        assertEq(j1 - i1, o1);
        assertEq(vault.positionCount(), 0, "DECREASE then BURN of the empty NFT never hits the burn-only lock");
    }

    function test_enter_accessAndBounds() public {
        PoolKey memory k = _hookPool(type(NormalHook).creationCode, abi.encode(PM), FLAGS_NORMAL);
        vm.prank(bob);
        vm.expectRevert(LeadlineVaultHook.NotCurator.selector);
        vault.enter(k, TL, TU, L, "");

        PoolKey memory wrong = _key(address(k.hooks), true, 60); // ETH/A pair
        PM.initialize(wrong, SQRT_PRICE_1_1);
        vm.prank(curator);
        vm.expectRevert(LeadlineVaultHook.WrongPair.selector);
        vault.enter(wrong, TL, TU, L, "");

        // cap: one target > 60% of book TVL
        vm.prank(curator);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.CapExceeded.selector, 0));
        vault.enter(k, TL, TU, 12e20, ""); // ~70e18 of 100e18

        // rate limit
        _enter(k, L / 4);
        vm.prank(curator);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.RateLimited.selector, block.number + MIN_BLOCKS));
        vault.enter(k, TL, TU, L / 4, "");

        // max positions
        for (uint256 i; i < 3; i++) _enter(home, L / 4);
        vm.roll(block.number + MIN_BLOCKS);
        vm.prank(curator);
        vm.expectRevert(LeadlineVaultHook.TooManyPositions.selector);
        vault.enter(home, TL, TU, L / 4, "");
    }

    function test_curatorReplacement_ownerOnly() public {
        vm.prank(bob);
        vm.expectRevert();
        vault.setCurator(bob);
        vm.prank(owner_);
        vault.setCurator(bob);
        vm.roll(block.number + MIN_BLOCKS);
        vm.prank(curator);
        vm.expectRevert(LeadlineVaultHook.NotCurator.selector);
        vault.enter(home, TL, TU, L, "");
        vm.prank(bob);
        vault.enter(home, TL, TU, L, "");
    }

    function test_exit_onlyCuratorOrOwner_returnsToIdle() public {
        uint256 idx = _enter(home, L);
        vm.prank(bob);
        vm.expectRevert(LeadlineVaultHook.NotCuratorOrOwner.selector);
        vault.exit(idx);
        vm.prank(owner_);
        vault.exit(idx); // emergency exit by owner
        (uint256 i0, uint256 i1) = vault.idleBalances();
        assertApproxEqAbs(i0, SEED, 2, "all back to idle");
        assertApproxEqAbs(i1, SEED, 2);
    }

    // ================================================================ shares: pro-rata, no spot
    function test_deposit_withdraw_roundTrip_noValueCreated() public {
        _enter(home, L);
        _enter(_hookPool(type(NormalHook).creationCode, abi.encode(PM), FLAGS_NORMAL), L);
        uint256[] memory ps = _perShare();
        uint256 v0 = _value(bob);
        uint256 g0 = gasleft();
        vm.prank(bob);
        vault.deposit(5e17, type(uint256).max, type(uint256).max, bob);
        console2.log("deposit gas (2 positions)", g0 - gasleft());
        _assertNotDiluted(ps, "deposit diluted holders");
        g0 = gasleft();
        vm.prank(bob);
        vault.withdraw(5e17, 0, 0, bob);
        console2.log("withdraw gas (2 positions)", g0 - gasleft());
        _assertNotDiluted(ps, "withdraw diluted holders");
        assertLe(_value(bob), v0, "round trip never creates value");
        assertGe(_value(bob) + 10, v0, "round trip loses at most rounding");
    }

    function testFuzz_depositWithdraw_neverDilutes(uint256 s, uint256 w) public {
        _enter(home, L);
        s = bound(s, 1e9, 3e18);
        uint256[] memory ps = _perShare();
        vm.prank(bob);
        vault.deposit(s, type(uint256).max, type(uint256).max, bob);
        _assertNotDiluted(ps, "deposit");
        ps = _perShare();
        w = bound(w, 1, s);
        vm.prank(bob);
        vault.withdraw(w, 0, 0, bob);
        _assertNotDiluted(ps, "withdraw");
    }

    /// @dev Arrakis-V1-class attack: move the price, deposit, move it back, withdraw. Must not profit.
    function test_manipulation_depositAtMovedPrice_noProfit() public {
        _enter(home, L);
        _fund(eve);
        uint256 v0 = _value(eve);
        uint256[] memory ps = _perShare();
        _swap(eve, home, true, -int256(8e18)); // push price down hard (vault is the only LP)
        vm.prank(eve);
        vault.deposit(1e18, type(uint256).max, type(uint256).max, eve); // doubles supply at the moved price
        _swap(eve, home, false, -int256(8e18)); // push it back
        uint256 bal = shares.balanceOf(eve);
        vm.prank(eve);
        vault.withdraw(bal, 0, 0, eve);
        console2.log("attacker start / end value", v0, _value(eve));
        assertLe(_value(eve), v0, "attacker extracted value");
        _assertNotDiluted(ps, "honest holder lost liquidity or idle per share");
    }

    function test_manipulation_withdrawAtMovedPrice_noProfit() public {
        _enter(home, L);
        vm.prank(eve);
        vault.deposit(1e18, type(uint256).max, type(uint256).max, eve); // fair entry
        uint256 bal = shares.balanceOf(eve);
        uint256 v0 = _value(eve);
        uint256[] memory ps = _perShare();
        uint256 fair = _fairWithdrawValue(eve, bal); // what an honest withdraw at the fair price returns

        _swap(eve, home, true, -int256(8e18));
        vm.prank(eve);
        vault.withdraw(bal, 0, 0, eve);
        _swap(eve, home, false, -int256(8e18));
        console2.log("attacker gain / fair withdraw", _value(eve) - v0, fair);
        assertLe(_value(eve), v0 + fair, "attacker beat a fair withdraw");
        uint256[] memory pa = _perShare();
        assertGe(pa[0], ps[0], "remaining holder lost liquidity per share");
    }

    /// @dev value (1:1) `who` would get by withdrawing `bal` shares right now; state is reverted afterwards.
    function _fairWithdrawValue(address who, uint256 bal) internal returns (uint256 v) {
        uint256 snap = vm.snapshotState();
        uint256 before_ = _value(who);
        vm.prank(who);
        vault.withdraw(bal, 0, 0, who);
        v = _value(who) - before_;
        vm.revertToState(snap);
    }

    function test_fees_go_toExistingHolders_notToNewDepositor() public {
        _enter(home, L);
        for (uint256 i; i < 6; i++) {
            _swap(eve, home, i % 2 == 0, -int256(3e18)); // generate LP fees
        }
        (uint256 i0, uint256 i1) = vault.idleBalances();
        uint256 v0 = _value(bob);
        vm.prank(bob);
        vault.deposit(1e18, type(uint256).max, type(uint256).max, bob);
        (uint256 j0, uint256 j1) = vault.idleBalances();
        assertGt(j0 + j1, i0 + i1, "fees swept to idle before bob's deposit");
        vm.prank(bob);
        vault.withdraw(1e18, 0, 0, bob);
        assertLe(_value(bob), v0, "bob captured fees he didn't earn");
    }

    function test_donation_doesNotGiftNewDepositor() public {
        _enter(home, L);
        vm.prank(eve);
        tokenA.transfer(address(vault), 50e18); // donate to idle
        uint256 v0 = _value(bob);
        vm.prank(bob);
        vault.deposit(1e18, type(uint256).max, type(uint256).max, bob); // pays pro-rata of the donation too
        vm.prank(bob);
        vault.withdraw(1e18, 0, 0, bob);
        assertLe(_value(bob), v0);
    }

    function test_slippage_bounds() public {
        _enter(home, L);
        vm.prank(bob);
        vm.expectRevert(LeadlineVaultHook.Slippage.selector);
        vault.deposit(1e18, 1, 1, bob);
        vm.prank(bob);
        vault.deposit(1e18, type(uint256).max, type(uint256).max, bob);
        vm.prank(bob);
        vm.expectRevert(LeadlineVaultHook.Slippage.selector);
        vault.withdraw(1e18, type(uint256).max, 0, bob);
    }

    function test_firstDeposit_rules_and_noFreeShares() public {
        LeadlineVaultHook v2 = _deployVault(Currency.wrap(address(tokenA)), Currency.wrap(address(tokenB)));
        vm.startPrank(bob);
        tokenA.approve(address(v2), type(uint256).max);
        tokenB.approve(address(v2), type(uint256).max);
        vm.expectRevert(LeadlineVaultHook.ZeroShares.selector);
        v2.deposit(0, 0, 0, bob);
        v2.deposit(0, 1e18, 1e18, bob);
        assertEq(v2.shares().balanceOf(bob), v2.INITIAL_SHARES());
        vm.expectRevert(LeadlineVaultHook.BadValue.selector);
        v2.deposit{value: 1}(1e18, type(uint256).max, type(uint256).max, bob); // no native leg in this pair
        vm.stopPrank();
    }

    // ================================================================ limit 1: a hook that turns bad after entry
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

    function _enterIn(LeadlineVaultHook v, PoolKey memory k, uint128 liq) internal returns (uint256) {
        vm.prank(curator);
        return v.enter(k, TL, TU, liq, "");
    }

    function _state(LeadlineVaultHook v, uint256 i) internal view returns (uint64 lastProbe, bool quarantined, uint128 liq) {
        (,, liq,,, lastProbe, quarantined) = v.positionAt(i);
    }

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
        uint256 loss = total - got;
        console2.log("TVL / position / loss", total, b0 + b1, loss);
        assertApproxEqRel(loss, (b0 + b1) / 10, 0.01e18, "the fee really hit that slice (10%)");
        assertLe(loss * 10_000, total * 2000 * 1000 / 10_000 + total / 100, "loss <= first tranche (20%) x fee (10%)");
    }

    function _bookOf(LeadlineVaultHook v, uint256 i) internal view returns (uint256 b0, uint256 b1) {
        (,,, b0, b1,,) = v.positionAt(i);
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
        vm.prank(curator);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.CapExceeded.selector, 0));
        v.enter(home2, TL, TU, L, ""); // ~11.6% > first tranche 10%

        _enterIn(v, home2, 1.5e20); // ~8.7%: ok
        vm.prank(curator);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.CapExceeded.selector, 0));
        v.enter(home2, TL, TU, 1e20, ""); // total ~14.5% > 10%, position not yet seasoned

        vm.roll(block.number + 99); // 1 block short of probation
        v.probe(0);
        vm.prank(curator);
        vm.expectRevert(abi.encodeWithSelector(LeadlineVaultHook.CapExceeded.selector, 0));
        v.enter(home2, TL, TU, 1e20, ""); // probe was before probation ended => not seasoned

        vm.roll(block.number + 1);
        v.probe(0); // after probation ends, and it passes
        _enterIn(v, home2, 1e20); // seasoned: cap is now 25% => ok (~14.5%)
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

    // ================================================================ native ETH vault
    function test_nativeVault_endToEnd() public {
        LeadlineVaultHook nv = _deployVault(Currency.wrap(address(0)), Currency.wrap(address(tokenA)));
        LeadlineShares ns = nv.shares();
        PoolKey memory nh = PoolKey(Currency.wrap(address(0)), Currency.wrap(address(tokenA)), 3000, 60, IHooks(address(nv)));
        PM.initialize(nh, SQRT_PRICE_1_1);
        vm.prank(alice);
        tokenA.approve(address(nv), type(uint256).max);
        vm.prank(bob);
        tokenA.approve(address(nv), type(uint256).max);

        vm.prank(alice);
        vm.expectRevert(LeadlineVaultHook.BadValue.selector);
        nv.deposit(0, SEED, SEED, alice); // ETH leg must be sent
        vm.prank(alice);
        nv.deposit{value: SEED}(0, SEED, SEED, alice);

        vm.roll(block.number + MIN_BLOCKS);
        vm.prank(curator);
        nv.enter(nh, TL, TU, L, "");

        uint256 eth0 = bob.balance;
        uint256 a0 = tokenA.balanceOf(bob);
        vm.prank(bob);
        vm.expectRevert(LeadlineVaultHook.BadValue.selector); // half the vault needs ~50 ETH
        nv.deposit{value: 10e18}(5e17, type(uint256).max, type(uint256).max, bob);
        vm.prank(bob);
        (uint256 p0,) = nv.deposit{value: 80e18}(5e17, type(uint256).max, type(uint256).max, bob);
        assertEq(eth0 - bob.balance, p0, "excess ETH refunded");
        uint256 bobShares = ns.balanceOf(bob);
        vm.prank(bob);
        nv.withdraw(bobShares, 0, 0, bob);
        assertLe(bob.balance + tokenA.balanceOf(bob), eth0 + a0, "no value created");
        assertGe(bob.balance + tokenA.balanceOf(bob) + 10, eth0 + a0, "only rounding lost");
    }
}
