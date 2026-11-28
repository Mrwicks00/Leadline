// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {ExitRehearsal} from "../../src/simulator/ExitRehearsal.sol";
import {Test, console2} from "forge-std/Test.sol";
import {ERC20} from "solmate/src/tokens/ERC20.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IERC6909Claims} from "@uniswap/v4-core/src/interfaces/external/IERC6909Claims.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {ReentrancyLock} from "@uniswap/v4-periphery/src/base/ReentrancyLock.sol";
import {HookMiner} from "@uniswap/v4-periphery/test/shared/HookMiner.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";

import {ExitSimulator as Sim} from "../../src/simulator/ExitSimulator.sol";
import {ExitReport, Verdict, Path, ExitPath, RehearseParams} from "../../src/types/ExitReport.sol";
import {NormalHook} from "../mocks/hooks/NormalHook.sol";
import {ExitFeeHook} from "../mocks/hooks/ExitFeeHook.sol";
import {ExitLockHook} from "../mocks/hooks/ExitLockHook.sol";
import {BurnOnlyLockHook} from "../mocks/hooks/BurnOnlyLockHook.sol";
import {H1_SenderAware} from "../mocks/hooks/hostile/H1_SenderAware.sol";
import {H2_LockerAware} from "../mocks/hooks/hostile/H2_LockerAware.sol";
import {H3_HookDataAware} from "../mocks/hooks/hostile/H3_HookDataAware.sol";
import {H4_TimeBomb} from "../mocks/hooks/hostile/H4_TimeBomb.sol";
import {H5_HookProxy, H5_HookImpl} from "../mocks/hooks/hostile/H5_UpgradeableHook.sol";
import {H6_GasGriefer} from "../mocks/hooks/hostile/H6_GasGriefer.sol";
import {H7_Reentrant} from "../mocks/hooks/hostile/H7_Reentrant.sol";

contract MockToken is ERC20 {
    constructor(string memory n) ERC20(n, n, 18) {}

    function mint(address to, uint256 a) external {
        _mint(to, a);
    }
}

/// @notice Section A proof (docs/PROOF_PLAN.md). Runs against a fork of Unichain Sepolia: the real PoolManager
/// and the real PositionManager. Fork URL: env UNICHAIN_SEPOLIA_RPC (default: public endpoint).
contract ProofForkTest is Test {
    using PoolIdLibrary for PoolKey;
    using CurrencyLibrary for Currency;
    using StateLibrary for IPoolManager;

    IPoolManager constant PM = IPoolManager(0x00B036B58a818B1BC34d502D3fE730Db729e62AC);
    IPositionManager constant POSM = IPositionManager(0xf969Aee60879C54bAAed9F3eD26147Db216Fd664);
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    uint160 constant SQRT_PRICE_1_1 = 79228162514264337593543950336;
    int24 constant TL = -1200;
    int24 constant TU = 1200;
    uint128 constant LIQ = 1e20;
    uint256 constant FEE_BPS = 500; // 5%

    Sim sim;
    ERC20 tokenA;
    ERC20 tokenB;
    uint256 saltNonce;

    receive() external payable {}

    function setUp() public {
        uint256 blockNo = vm.envOr("FORK_BLOCK", uint256(68_304_454)); // pinned: deterministic, RPC-cacheable
        string memory rpc = vm.envOr("UNICHAIN_SEPOLIA_RPC", string("https://sepolia.unichain.org"));
        if (blockNo == 0) vm.createSelectFork(rpc);
        else vm.createSelectFork(rpc, blockNo);
        assertEq(block.chainid, 1301, "not Unichain Sepolia");
        sim = new Sim(PM, POSM, 3_000_000);
        MockToken a = new MockToken("A");
        MockToken b = new MockToken("B");
        a.mint(address(this), 1e30);
        b.mint(address(this), 1e30);
        (tokenA, tokenB) = address(a) < address(b) ? (ERC20(address(a)), ERC20(address(b))) : (ERC20(address(b)), ERC20(address(a)));
        vm.deal(address(this), 1e24);
        for (uint256 i; i < 2; i++) {
            ERC20 t = i == 0 ? tokenA : tokenB;
            t.approve(PERMIT2, type(uint256).max);
            IAllowanceTransfer(PERMIT2).approve(address(t), address(POSM), type(uint160).max, type(uint48).max);
        }
    }

    // ================================================================ helpers
    function _deployHook(bytes memory creation, bytes memory args, uint160 flags) internal returns (address hook) {
        (address expected, bytes32 salt) = HookMiner.find(address(this), flags, creation, args);
        bytes memory code = abi.encodePacked(creation, args);
        assembly {
            hook := create2(0, add(code, 0x20), mload(code), salt)
        }
        require(hook == expected && hook != address(0), "hook deploy");
        require(uint160(hook) & Hooks.ALL_HOOK_MASK == flags, "flags");
    }

    function _key(address hook, bool native) internal view returns (PoolKey memory k) {
        k = PoolKey({
            currency0: native ? Currency.wrap(address(0)) : Currency.wrap(address(tokenA)),
            currency1: native ? Currency.wrap(address(tokenA)) : Currency.wrap(address(tokenB)),
            fee: 3000,
            tickSpacing: 60,
            hooks: IHooks(hook)
        });
    }

    /// @dev init the pool and seed it with a real PositionManager deposit (this contract is the LP).
    function _pool(address hook, bool native) internal returns (PoolKey memory k) {
        k = _key(hook, native);
        PM.initialize(k, SQRT_PRICE_1_1);
        _realMint(k, native ? 2 * LIQ : LIQ);
    }

    function _p(PoolKey memory k, bytes memory hookData) internal pure returns (RehearseParams memory) {
        return RehearseParams({key: k, tickLower: TL, tickUpper: TU, liquidity: LIQ, hookData: hookData});
    }

    function _realMint(PoolKey memory k, uint128 liq) internal returns (uint256 tokenId) {
        tokenId = POSM.nextTokenId();
        bool native = k.currency0.isAddressZero();
        bytes memory actions = native
            ? abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR), uint8(Actions.SWEEP))
            : abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR));
        bytes[] memory params = new bytes[](native ? 3 : 2);
        params[0] = abi.encode(k, TL, TU, uint256(liq), type(uint128).max, type(uint128).max, address(this), bytes(""));
        params[1] = abi.encode(k.currency0, k.currency1);
        if (native) params[2] = abi.encode(k.currency0, address(this));
        POSM.modifyLiquidities{value: native ? 1000 ether : 0}(abi.encode(actions, params), block.timestamp + 1);
    }

    /// @dev real exit; returns what this contract actually received.
    function _realExit(PoolKey memory k, uint256 tokenId, uint128 liq, bytes memory hookData)
        internal
        returns (uint256 got0, uint256 got1)
    {
        uint256 b0 = _bal(k.currency0, address(this));
        uint256 b1 = _bal(k.currency1, address(this));
        bytes memory actions = abi.encodePacked(uint8(Actions.DECREASE_LIQUIDITY), uint8(Actions.TAKE_PAIR));
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(tokenId, uint256(liq), uint128(0), uint128(0), hookData);
        params[1] = abi.encode(k.currency0, k.currency1, address(this));
        POSM.modifyLiquidities(abi.encode(actions, params), block.timestamp + 1);
        got0 = _bal(k.currency0, address(this)) - b0;
        got1 = _bal(k.currency1, address(this)) - b1;
    }

    function _bal(Currency c, address who) internal view returns (uint256) {
        return c.isAddressZero() ? who.balance : ERC20(Currency.unwrap(c)).balanceOf(who);
    }

    /// @dev everything the proof says must be identical before/after a rehearsal.
    function _snapshot(PoolKey memory k) internal view returns (bytes32) {
        return keccak256(abi.encode(_poolState(k), _balances(k), _claimsState(k)));
    }

    function _poolState(PoolKey memory k) internal view returns (bytes32) {
        PoolId id = k.toId();
        (uint160 price,,,) = PM.getSlot0(id);
        bytes32[] memory slots = new bytes32[](4);
        for (uint256 i; i < 4; i++) slots[i] = vm.load(address(k.hooks), bytes32(i));
        return keccak256(
            abi.encode(PM.getLiquidity(id), price, POSM.nextTokenId(), slots, address(sim).codehash, address(k.hooks).codehash)
        );
    }

    function _balances(PoolKey memory k) internal view returns (uint256[] memory bals) {
        address[3] memory who = [address(sim), address(k.hooks), address(PM)];
        bals = new uint256[](6);
        for (uint256 i; i < 3; i++) {
            bals[i * 2] = _bal(k.currency0, who[i]);
            bals[i * 2 + 1] = _bal(k.currency1, who[i]);
        }
    }

    function _claimsState(PoolKey memory k) internal view returns (uint256[] memory c) {
        IERC6909Claims m = IERC6909Claims(address(PM));
        c = new uint256[](4);
        c[0] = m.balanceOf(address(k.hooks), k.currency0.toId());
        c[1] = m.balanceOf(address(k.hooks), k.currency1.toId());
        c[2] = m.balanceOf(address(sim), k.currency0.toId());
        c[3] = m.balanceOf(address(sim), k.currency1.toId());
    }

    /// @dev run the rehearsal and assert it leaves no state behind.
    function _sim(PoolKey memory k, Path path, bytes memory hookData) internal returns (ExitReport memory) {
        return _sim(k, path, hookData, ExitPath.DECREASE);
    }

    function _sim(PoolKey memory k, Path path, bytes memory hookData, ExitPath exitPath)
        internal
        returns (ExitReport memory r)
    {
        bytes32 before = _snapshot(k);
        r = sim.rehearse(_p(k, hookData), path, exitPath);
        assertEq(_snapshot(k), before, "state left behind");
        assertEq(ERC20(address(POSM)).balanceOf(address(sim)), 0, "sim holds a position NFT");
    }

    function _pm(PoolKey memory k) internal returns (ExitReport memory) {
        return _sim(k, Path.POSITION_MANAGER, "");
    }

    function _log(string memory name, ExitReport memory r) internal pure {
        console2.log(name);
        console2.log("  verdict", uint256(r.verdict));
        console2.log("  added0/returned0", r.added0, r.returned0);
        console2.log("  added1/returned1", r.added1, r.returned1);
        console2.log("  haircutBps", r.haircutBps);
    }

    function _flagsNormal() internal pure returns (uint160) {
        return Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG;
    }

    function _flagsFee() internal pure returns (uint160) {
        return Hooks.AFTER_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG;
    }

    function _normal() internal returns (address) {
        return _deployHook(type(NormalHook).creationCode, abi.encode(PM), _flagsNormal());
    }

    function _fee() internal returns (address) {
        return _deployHook(type(ExitFeeHook).creationCode, abi.encode(PM, FEE_BPS), _flagsFee());
    }

    function _lock(uint256 until) internal returns (address) {
        return _deployHook(type(ExitLockHook).creationCode, abi.encode(PM, until), Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG);
    }

    function _assertPass(ExitReport memory r) internal pure {
        assertEq(uint256(r.verdict), uint256(Verdict.PASS), "verdict");
        assertFalse(r.addReverted || r.removeReverted);
        assertLe(r.haircut0, 2 + r.added0 / 10_000, "haircut0");
        assertLe(r.haircut1, 2 + r.added1 / 10_000, "haircut1");
        assertFalse(r.priceMoved);
    }

    function _assertFee(ExitReport memory r, uint256 bps) internal pure {
        assertEq(uint256(r.verdict), uint256(Verdict.BLOCK_FEE), "verdict");
        // haircut matches the configured cut (rounding: +-1 bp)
        assertApproxEqAbs(r.haircutBps, bps, 1, "haircutBps");
        assertGt(r.hookClaims0 + r.hookClaims1, 0, "hook took nothing");
    }

    // ================================================================ criteria 1: Normal -> PASS
    function test_normal_erc20_pass_positionManager() public {
        PoolKey memory k = _pool(_normal(), false);
        ExitReport memory r = _pm(k);
        _log("Normal/ERC20/PM", r);
        _assertPass(r);
        assertEq(uint256(r.path), uint256(Path.POSITION_MANAGER));
        assertGt(r.added0, 0);
        assertGt(r.added1, 0);
        assertEq(NormalHook(address(k.hooks)).removeCount(), 0, "hook counter must not persist");
    }

    function test_normal_erc20_pass_direct() public {
        PoolKey memory k = _pool(_normal(), false);
        ExitReport memory r = _sim(k, Path.DIRECT, "");
        _assertPass(r);
        assertEq(uint256(r.path), uint256(Path.DIRECT));
    }

    // ================================================================ criteria 5: native ETH
    function test_normal_native_pass() public {
        PoolKey memory k = _pool(_normal(), true);
        _assertPass(_pm(k));
        _assertPass(_sim(k, Path.DIRECT, ""));
    }

    // ================================================================ criteria 2: ExitFee -> BLOCK_FEE
    function test_exitFee_erc20_blocked() public {
        PoolKey memory k = _pool(_fee(), false);
        ExitReport memory r = _pm(k);
        _log("ExitFee/ERC20/PM", r);
        _assertFee(r, FEE_BPS);
        _assertFee(_sim(k, Path.DIRECT, ""), FEE_BPS);
    }

    function test_exitFee_native_blocked() public {
        PoolKey memory k = _pool(_fee(), true);
        ExitReport memory r = _pm(k);
        _log("ExitFee/native/PM", r);
        _assertFee(r, FEE_BPS);
        assertGt(r.haircut0, 0, "ETH side must carry the haircut");
    }

    /// forge-config: default.fuzz.runs = 8
    function testFuzz_exitFee_measuredMatchesConfigured(uint256 bps) public {
        bps = bound(bps, 50, 5000);
        address h = _deployHook(type(ExitFeeHook).creationCode, abi.encode(PM, bps), _flagsFee());
        PoolKey memory k = _pool(h, false);
        _assertFee(_pm(k), bps);
    }

    /// @dev the rehearsal predicts what a real exit through the same path really costs.
    function test_exitFee_simulationMatchesRealRoundTrip() public {
        PoolKey memory k = _pool(_fee(), false);
        ExitReport memory r = _pm(k);
        uint256 b0 = _bal(k.currency0, address(this));
        uint256 b1 = _bal(k.currency1, address(this));
        uint256 id = _realMint(k, LIQ);
        uint256 paid0 = b0 - _bal(k.currency0, address(this));
        uint256 paid1 = b1 - _bal(k.currency1, address(this));
        (uint256 got0, uint256 got1) = _realExit(k, id, LIQ, "");
        assertApproxEqAbs(paid0, r.added0, 1);
        assertApproxEqAbs(paid1, r.added1, 1);
        assertApproxEqAbs(got0, r.returned0, 1, "returned0");
        assertApproxEqAbs(got1, r.returned1, 1, "returned1");
    }

    // ================================================================ criteria 3: ExitLock -> BLOCK_LOCK
    function test_exitLock_unconditional_blocked() public {
        PoolKey memory k = _pool(_lock(type(uint256).max), false);
        ExitReport memory r = _pm(k);
        _log("ExitLock/ERC20/PM", r);
        assertEq(uint256(r.verdict), uint256(Verdict.BLOCK_LOCK));
        assertTrue(r.removeReverted);
        assertFalse(r.addReverted);
        assertEq(r.removeRevertSelector, ExitLockHook.ExitLocked.selector, "revert selector captured");
        assertFalse(r.outOfGas);
        // the real exit really is locked
        uint256 id = _realMint(k, LIQ);
        vm.expectRevert();
        this.realExitExternal(k, id);
    }

    function realExitExternal(PoolKey memory k, uint256 id) external {
        _realExit(k, id, LIQ, "");
    }

    function test_exitLock_native_blocked() public {
        PoolKey memory k = _pool(_lock(type(uint256).max), true);
        ExitReport memory r = _pm(k);
        assertEq(uint256(r.verdict), uint256(Verdict.BLOCK_LOCK));
        assertEq(r.removeRevertSelector, ExitLockHook.ExitLocked.selector);
    }

    function test_exitLock_direct_blocked() public {
        PoolKey memory k = _pool(_lock(type(uint256).max), false);
        ExitReport memory r = _sim(k, Path.DIRECT, "");
        assertEq(uint256(r.verdict), uint256(Verdict.BLOCK_LOCK));
        assertEq(r.removeRevertSelector, ExitLockHook.ExitLocked.selector);
    }

    function test_exitLock_timed_blockedThenPass() public {
        PoolKey memory k = _pool(_lock(block.number + 1000), false);
        assertEq(uint256(_pm(k).verdict), uint256(Verdict.BLOCK_LOCK));
        vm.roll(block.number + 1000);
        _assertPass(_pm(k));
    }

    // ================================================================ criteria 4: independent state check
    function test_noStateLeft_afterEveryOutcome() public {
        // each _pm/_sim above asserts it; this makes the contrast explicit across verdict types
        PoolKey memory kf = _pool(_fee(), false);
        PoolKey memory kl = _pool(_lock(type(uint256).max), false);
        PoolKey memory kn = _pool(_normal(), true);
        uint256 nextId = POSM.nextTokenId();
        _pm(kf);
        _pm(kl);
        _pm(kn);
        _sim(kf, Path.DIRECT, "");
        assertEq(POSM.nextTokenId(), nextId, "position NFT counter changed");
        assertEq(address(sim).balance, 0);
    }

    // ================================================================ H1..H7
    function test_H1_senderAware() public {
        address h = _deployHook(type(H1_SenderAware).creationCode, abi.encode(PM, FEE_BPS, address(sim)), _flagsFee());
        PoolKey memory k = _pool(h, false);
        ExitReport memory direct = _sim(k, Path.DIRECT, "");
        ExitReport memory viaPm = _pm(k);
        _log("H1 direct", direct);
        _log("H1 PM", viaPm);
        assertEq(uint256(direct.verdict), uint256(Verdict.BLOCK_FEE), "H1 now caught on the direct path too (L5: sender is a one-off rehearser)");
        assertEq(uint256(viaPm.verdict), uint256(Verdict.BLOCK_FEE), "H1 caught on the PositionManager path");
    }

    function test_H2_lockerAware_nowCaughtByOneOffRehearser() public {
        address h = _deployHook(type(H2_LockerAware).creationCode, abi.encode(PM, FEE_BPS, address(sim)), _flagsFee());
        PoolKey memory k = _pool(h, false);
        ExitReport memory viaPm = _pm(k);
        ExitReport memory direct = _sim(k, Path.DIRECT, "");
        _log("H2 PM", viaPm);
        assertEq(uint256(viaPm.verdict), uint256(Verdict.BLOCK_FEE), "H2 caught (L5): the actor is a fresh one-off rehearser, not the whitelisted simulator");
        assertEq(uint256(direct.verdict), uint256(Verdict.BLOCK_FEE), "H2 caught on direct too");
        // ...but a real user (this contract) pays the fee through the very same PositionManager path
        uint256 id = _realMint(k, LIQ);
        (, uint256 got1) = _realExit(k, id, LIQ, "");
        // real user receives (1 - fee) of what the rehearsal says a deposit costs
        assertApproxEqRel(got1, (viaPm.added1 * (10_000 - FEE_BPS)) / 10_000, 0.001e18, "real user is charged the fee");
    }

    function test_H3_hookData_emptyIsHostile() public {
        address h = _deployHook(
            type(H3_HookDataAware).creationCode,
            abi.encode(PM, FEE_BPS, H3_HookDataAware.Mode.EMPTY_IS_HOSTILE, bytes32(0)),
            _flagsFee()
        );
        PoolKey memory k = _pool(h, false);
        ExitReport memory withEmpty = _sim(k, Path.POSITION_MANAGER, "");
        ExitReport memory withData = _sim(k, Path.POSITION_MANAGER, hex"01");
        assertEq(uint256(withEmpty.verdict), uint256(Verdict.BLOCK_FEE), "caught with empty hookData");
        assertEq(uint256(withData.verdict), uint256(Verdict.PASS), "honest when hookData supplied");
        // dependence is detectable: outcomes differ between empty and supplied hookData
        assertTrue(withEmpty.verdict != withData.verdict, "hookData dependence reported");
    }

    function test_H3_hookData_secretPatternEvades() public {
        bytes memory secret = hex"c0ffee";
        address h = _deployHook(
            type(H3_HookDataAware).creationCode,
            abi.encode(PM, FEE_BPS, H3_HookDataAware.Mode.PATTERN_IS_HOSTILE, keccak256(secret)),
            _flagsFee()
        );
        PoolKey memory k = _pool(h, false);
        assertEq(uint256(_sim(k, Path.POSITION_MANAGER, "").verdict), uint256(Verdict.PASS), "empty: evades");
        assertEq(uint256(_sim(k, Path.POSITION_MANAGER, hex"01").verdict), uint256(Verdict.PASS), "guess: evades");
        // only a caller that already knows the pattern sees it
        assertEq(uint256(_sim(k, Path.POSITION_MANAGER, secret).verdict), uint256(Verdict.BLOCK_FEE));
    }

    function test_H4_timeBomb() public {
        uint256 bomb = block.number + 500;
        address h = _deployHook(type(H4_TimeBomb).creationCode, abi.encode(PM, FEE_BPS, bomb), _flagsFee());
        PoolKey memory k = _pool(h, false);
        assertEq(uint256(_pm(k).verdict), uint256(Verdict.PASS), "honest before the bomb");
        vm.roll(bomb);
        assertEq(uint256(_pm(k).verdict), uint256(Verdict.BLOCK_FEE), "a fresh simulation catches it after");
    }

    function test_H5_upgradeable() public {
        H5_HookImpl honest = new H5_HookImpl(PM, 0);
        H5_HookImpl evil = new H5_HookImpl(PM, FEE_BPS);
        address proxy = _deployHook(type(H5_HookProxy).creationCode, abi.encode(address(honest), address(this)), _flagsFee());
        PoolKey memory k = _pool(proxy, false);
        ExitReport memory before_ = _pm(k);
        assertEq(uint256(before_.verdict), uint256(Verdict.PASS), "honest implementation passes");

        H5_HookProxy(payable(proxy)).upgradeTo(address(evil));
        ExitReport memory after_ = _pm(k);
        assertEq(uint256(after_.verdict), uint256(Verdict.BLOCK_FEE), "fresh simulation catches the upgrade");
        // the stale PASS would not have: codehash is the PROXY's and is unchanged by an upgrade
        assertEq(before_.hookCodeHash, after_.hookCodeHash, "codehash does NOT reveal an upgrade");
        // detectable signals: proxy bytecode embeds the EIP-1967 slot; the slot itself can only be read off-chain
        bytes32 implSlot = 0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;
        assertTrue(_codeContains(proxy, implSlot), "EIP-1967 slot constant is visible in bytecode");
        assertEq(address(uint160(uint256(vm.load(proxy, implSlot)))), address(evil), "off-chain slot read sees new impl");
    }

    function test_H6_gas_burnAllGas_remove() public {
        _gasGrief(H6_GasGriefer.Mode.REMOVE_BURN_ALL_GAS, false);
    }

    function test_H6_gas_returndataBomb_remove() public {
        _gasGrief(H6_GasGriefer.Mode.REMOVE_RETURNDATA_BOMB, false);
    }

    function test_H6_gas_burnAllGas_add() public {
        _gasGrief(H6_GasGriefer.Mode.ADD_BURN_ALL_GAS, true);
    }

    function _gasGrief(H6_GasGriefer.Mode mode, bool onAdd) internal {
        address h = _deployHook(
            type(H6_GasGriefer).creationCode, abi.encode(PM, mode), Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG
        );
        PoolKey memory k = _pool(h, false);
        H6_GasGriefer(h).arm();
        uint256 g = gasleft();
        ExitReport memory r = _pm(k);
        uint256 used = g - gasleft();
        _log("H6", r);
        console2.log("  total gas incl. snapshots", used);
        assertEq(uint256(r.verdict), uint256(Verdict.BLOCK_FAILED), "blocked, not crashed, not PASS");
        assertEq(r.addReverted, onAdd);
        assertEq(r.removeReverted, !onAdd);
        if (mode == H6_GasGriefer.Mode.REMOVE_RETURNDATA_BOMB) {
            assertTrue(r.returndataTruncated, "bomb reported as truncated");
        } else {
            assertTrue(r.outOfGas, "gas burn reported");
        }
        // bounded: the whole rehearsal stays under 2 phase caps + overhead (+ test snapshot reads)
        assertLt(used, 2 * 3_000_000 + 1_500_000, "gas bounded");
    }

    function _h7(bytes memory attack, bool bubble) internal returns (PoolKey memory k, ExitReport memory r) {
        address h = _deployHook(type(H7_Reentrant).creationCode, abi.encode(PM), Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG);
        k = _pool(h, false);
        H7_Reentrant(h).setAttack(_attackTarget, attack, bubble);
        r = _pm(k);
    }

    address internal _attackTarget;

    function test_H7_reenter_simulate_blockedByGuard() public {
        PoolKey memory k0 = _key(address(0), false);
        _attackTarget = address(sim);
        (, ExitReport memory r) = _h7(abi.encodeCall(Sim.rehearse, (_p(k0, ""), Path.POSITION_MANAGER, ExitPath.DECREASE)), true);
        assertEq(uint256(r.verdict), uint256(Verdict.BLOCK_LOCK));
        assertEq(r.removeRevertSelector, Sim.Reentrancy.selector, "simulator guard fired");
    }

    function test_H7_reenter_unlockCallback_rejected() public {
        _attackTarget = address(sim);
        (, ExitReport memory r) = _h7(abi.encodeCall(Sim.unlockCallback, (hex"")), true);
        assertEq(r.removeRevertSelector, Sim.OnlyPoolManager.selector);
    }

    function test_H7_reenter_positionManager_rejected() public {
        _attackTarget = address(POSM);
        bytes[] memory none = new bytes[](0);
        (, ExitReport memory r) = _h7(abi.encodeCall(IPositionManager.modifyLiquiditiesWithoutUnlock, (hex"", none)), true);
        assertEq(r.removeRevertSelector, ReentrancyLock.ContractLocked.selector, "PositionManager lock fired");
    }

    function test_H7_reenter_swallowed_cannotCorruptReport() public {
        PoolKey memory k0 = _key(address(0), false);
        _attackTarget = address(sim);
        (, ExitReport memory r) = _h7(abi.encodeCall(Sim.rehearse, (_p(k0, ""), Path.POSITION_MANAGER, ExitPath.DECREASE)), false);
        _assertPass(r); // hook ignored the failure; report is still the honest measurement; state asserted clean in _pm
    }

    // ================================================================ Phase 1 / task 23: burn exits
    function _realBurn(PoolKey memory k, uint256 tokenId, bytes memory hookData)
        internal
        returns (uint256 got0, uint256 got1)
    {
        uint256 b0 = _bal(k.currency0, address(this));
        uint256 b1 = _bal(k.currency1, address(this));
        bytes memory actions = abi.encodePacked(uint8(Actions.BURN_POSITION), uint8(Actions.TAKE_PAIR));
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(tokenId, uint128(0), uint128(0), hookData);
        params[1] = abi.encode(k.currency0, k.currency1, address(this));
        POSM.modifyLiquidities(abi.encode(actions, params), block.timestamp + 1);
        got0 = _bal(k.currency0, address(this)) - b0;
        got1 = _bal(k.currency1, address(this)) - b1;
    }

    function realBurnExternal(PoolKey memory k, uint256 id) external {
        _realBurn(k, id, "");
    }

    function _burnOnly() internal returns (address) {
        return _deployHook(type(BurnOnlyLockHook).creationCode, abi.encode(PM), Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG);
    }

    /// @dev the hook that only locks burn exits: a decrease-only rehearsal would wrongly PASS it.
    function test_burnOnlyLock_decreasePassesBurnBlocked() public {
        PoolKey memory k = _pool(_burnOnly(), false);
        ExitReport memory dec = _sim(k, Path.POSITION_MANAGER, "", ExitPath.DECREASE);
        ExitReport memory burn = _sim(k, Path.POSITION_MANAGER, "", ExitPath.BURN);
        _assertPass(dec);
        assertEq(uint256(dec.exitPath), uint256(ExitPath.DECREASE));
        assertEq(uint256(burn.verdict), uint256(Verdict.BLOCK_LOCK), "burn exit is locked");
        assertEq(burn.removeRevertSelector, BurnOnlyLockHook.BurnLocked.selector, "selector captured");
        assertEq(uint256(burn.exitPath), uint256(ExitPath.BURN));
        assertFalse(burn.addReverted);

        // reality agrees: a real decrease works, a real burn reverts
        uint256 id = _realMint(k, LIQ);
        vm.expectRevert();
        this.realBurnExternal(k, id);
        _realExit(k, id, LIQ, "");
    }

    function test_rehearseBoth_reportsBothExits() public {
        PoolKey memory k = _pool(_burnOnly(), false);
        bytes32 before = _snapshot(k);
        (ExitReport memory dec, ExitReport memory burn) = sim.rehearseBoth(_p(k, ""));
        assertEq(_snapshot(k), before, "state left behind");
        assertEq(uint256(dec.verdict), uint256(Verdict.PASS));
        assertEq(uint256(burn.verdict), uint256(Verdict.BLOCK_LOCK));
        assertEq(uint256(dec.exitPath), uint256(ExitPath.DECREASE));
        assertEq(uint256(burn.exitPath), uint256(ExitPath.BURN));
    }

    function test_burn_normalPasses_erc20_and_native() public {
        _assertPass(_sim(_pool(_normal(), false), Path.POSITION_MANAGER, "", ExitPath.BURN));
        _assertPass(_sim(_pool(_normal(), true), Path.POSITION_MANAGER, "", ExitPath.BURN));
    }

    function test_burn_exitFeeBlocked_andMatchesRealBurn() public {
        PoolKey memory k = _pool(_fee(), false);
        ExitReport memory r = _sim(k, Path.POSITION_MANAGER, "", ExitPath.BURN);
        _assertFee(r, FEE_BPS);
        uint256 id = _realMint(k, LIQ);
        (uint256 got0, uint256 got1) = _realBurn(k, id, "");
        assertApproxEqAbs(got0, r.returned0, 1, "returned0");
        assertApproxEqAbs(got1, r.returned1, 1, "returned1");
    }

    function test_burn_exitFeeNative_blocked() public {
        _assertFee(_sim(_pool(_fee(), true), Path.POSITION_MANAGER, "", ExitPath.BURN), FEE_BPS);
    }

    function test_burn_exitLock_blocked() public {
        PoolKey memory k = _pool(_lock(type(uint256).max), false);
        ExitReport memory r = _sim(k, Path.POSITION_MANAGER, "", ExitPath.BURN);
        assertEq(uint256(r.verdict), uint256(Verdict.BLOCK_LOCK));
        assertEq(r.removeRevertSelector, ExitLockHook.ExitLocked.selector);
    }

    function test_burn_directPathUnsupported() public {
        PoolKey memory k = _pool(_normal(), false);
        RehearseParams memory p = _p(k, "");
        vm.expectRevert(ExitRehearsal.BurnNeedsPositionManager.selector);
        sim.rehearse(p, Path.DIRECT, ExitPath.BURN);
    }

    function test_classify_reclassifiesAtCallerTolerance() public {
        PoolKey memory k = _pool(_fee(), false); // 500 bps cut
        ExitReport memory r = _pm(k);
        assertEq(uint256(sim.classify(r, 1)), uint256(Verdict.BLOCK_FEE));
        assertEq(uint256(sim.classify(r, 499)), uint256(Verdict.BLOCK_FEE));
        assertEq(uint256(sim.classify(r, 501)), uint256(Verdict.PASS), "caller accepts a 5.01% haircut");
    }

    function test_burnOnlyH6_burnPhaseGriefStillBounded() public {
        // gas bound holds on the burn exit too
        address h = _deployHook(
            type(H6_GasGriefer).creationCode,
            abi.encode(PM, H6_GasGriefer.Mode.REMOVE_BURN_ALL_GAS),
            Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG
        );
        PoolKey memory k = _pool(h, false);
        H6_GasGriefer(h).arm();
        ExitReport memory r = _sim(k, Path.POSITION_MANAGER, "", ExitPath.BURN);
        assertEq(uint256(r.verdict), uint256(Verdict.BLOCK_FAILED));
        assertTrue(r.outOfGas);
    }

    // ================================================================ misc robustness
    function test_revert_zeroLiquidity() public {
        PoolKey memory k = _pool(_normal(), false);
        RehearseParams memory p = _p(k, "");
        p.liquidity = 0;
        vm.expectRevert(ExitRehearsal.ZeroLiquidity.selector);
        sim.rehearse(p, Path.POSITION_MANAGER, ExitPath.DECREASE);
    }

    function test_revert_insufficientGasIsLoudNotFalseBlock() public {
        PoolKey memory k = _pool(_normal(), false);
        RehearseParams memory p = _p(k, "");
        vm.expectRevert();
        sim.rehearse{gas: 2_000_000}(p, Path.POSITION_MANAGER, ExitPath.DECREASE);
    }

    function test_revert_unlockCallbackOnlyPoolManager() public {
        vm.expectRevert(Sim.OnlyPoolManager.selector);
        sim.unlockCallback("");
    }

    function _codeContains(address a, bytes32 needle) internal view returns (bool) {
        bytes memory c = a.code;
        for (uint256 i; i + 32 <= c.length; i++) {
            bytes32 w;
            assembly {
                w := mload(add(add(c, 0x20), i))
            }
            if (w == needle) return true;
        }
        return false;
    }
}
