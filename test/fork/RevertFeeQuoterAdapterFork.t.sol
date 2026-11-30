// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";

import {ForkBase, ForkToken} from "./ForkBase.sol";
import {RevertFeeQuoterAdapter} from "../../src/adapters/RevertFeeQuoterAdapter.sol";
import {IPositionFeeQuoter} from "../../src/interfaces/IPositionFeeQuoter.sol";
import {VerdictRegistry} from "../../src/registry/VerdictRegistry.sol";
import {ExitSimulator} from "../../src/simulator/ExitSimulator.sol";
import {HookInspector} from "../../src/inspector/HookInspector.sol";
import {RegistryVerdict} from "../../src/types/Record.sol";

import {NormalHook} from "../mocks/hooks/NormalHook.sol";
import {ExitFeeHook} from "../mocks/hooks/ExitFeeHook.sol";
import {ExitLockHook} from "../mocks/hooks/ExitLockHook.sol";
import {H4_TimeBomb} from "../mocks/hooks/hostile/H4_TimeBomb.sol";
import {H5_HookProxy, H5_HookImpl} from "../mocks/hooks/hostile/H5_UpgradeableHook.sol";

/// @notice RevertFeeQuoterAdapter against the real Unichain Sepolia PositionManager, with real minted positions.
contract RevertFeeQuoterAdapterForkTest is ForkBase {
    using PoolIdLibrary for PoolKey;

    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    uint64 constant MAX_AGE = 30;

    ExitSimulator sim;
    HookInspector insp;
    VerdictRegistry reg;
    RevertFeeQuoterAdapter adapter;

    receive() external payable {}

    function setUp() public {
        _forkSetUp();
        sim = new ExitSimulator(PM, POSM, 3_000_000);
        insp = new HookInspector();
        reg = new VerdictRegistry(sim, insp, MAX_AGE, 2, 50); // tolerance 2 bps so a 1 bp hook still PASSes
        adapter = new RevertFeeQuoterAdapter(POSM, reg, MAX_AGE);
        ForkToken(address(tokenA)).mint(address(this), 1e30);
        ForkToken(address(tokenB)).mint(address(this), 1e30);
        vm.deal(address(this), 1e24);
        for (uint256 i; i < 2; i++) {
            ERC20Like t = ERC20Like(i == 0 ? address(tokenA) : address(tokenB));
            t.approve(PERMIT2, type(uint256).max);
            IAllowanceTransfer(PERMIT2).approve(address(t), address(POSM), type(uint160).max, type(uint48).max);
        }
    }

    function _mint(PoolKey memory k) internal returns (uint256 tokenId) {
        tokenId = POSM.nextTokenId();
        bool native = k.currency0 == Currency.wrap(address(0));
        bytes memory actions = native
            ? abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR), uint8(Actions.SWEEP))
            : abi.encodePacked(uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR));
        bytes[] memory params = new bytes[](native ? 3 : 2);
        params[0] = abi.encode(k, int24(-1200), int24(1200), uint256(1e18), type(uint128).max, type(uint128).max, address(this), bytes(""));
        params[1] = abi.encode(k.currency0, k.currency1);
        if (native) params[2] = abi.encode(k.currency0, address(this));
        POSM.modifyLiquidities{value: native ? 10 ether : 0}(abi.encode(actions, params), block.timestamp + 1);
    }

    /// @dev pool + a real position in it + a recorded canonical verdict.
    function _setup(bytes memory creation, bytes memory args, uint160 flags, bool native)
        internal
        returns (PoolKey memory k, uint256 tokenId, RegistryVerdict v)
    {
        k = _pool(_deployHook(creation, args, flags), native);
        tokenId = _mint(k);
        v = reg.recordCanonical(k);
    }

    // ---------------------------------------------------------------- PASS
    function test_pass_normalHook_zeroFees() public {
        (, uint256 id, RegistryVerdict v) = _setup(type(NormalHook).creationCode, abi.encode(PM), FLAGS_NORMAL, false);
        assertEq(uint256(v), uint256(RegistryVerdict.PASS));
        (uint256 o0, uint256 o1) = IPositionFeeQuoter(address(adapter)).quoteProtocolFees(id, 1e18, 2e18);
        assertEq(o0, 0);
        assertEq(o1, 0);
    }

    function test_pass_withSmallHookCut_quotesTheMeasuredBps() public {
        // 1 bp exit fee: haircut 1 bp is within the 2 bp tolerance, so the pool PASSes and the cut is quoted
        (, uint256 id, RegistryVerdict v) =
            _setup(type(ExitFeeHook).creationCode, abi.encode(PM, 1), FLAGS_FEE, false);
        assertEq(uint256(v), uint256(RegistryVerdict.PASS));
        (uint256 o0, uint256 o1) = adapter.quoteProtocolFees(id, 1e18, 123_456_789);
        assertEq(o0, 1e14, "1 bp of 1e18");
        assertEq(o1, 12_346, "ceil(123456789 / 10000)");
    }

    function test_pass_nativeEthPosition() public {
        (, uint256 id, RegistryVerdict v) = _setup(type(NormalHook).creationCode, abi.encode(PM), FLAGS_NORMAL, true);
        assertEq(uint256(v), uint256(RegistryVerdict.PASS));
        (uint256 o0,) = adapter.quoteProtocolFees(id, 5e18, 0);
        assertEq(o0, 0);
    }

    function test_pass_noHookPool() public {
        PoolKey memory k = _pool(address(0), false);
        uint256 id = _mint(k);
        reg.recordCanonical(k);
        (uint256 o0, uint256 o1) = adapter.quoteProtocolFees(id, 1e18, 1e18);
        assertEq(o0 + o1, 0);
    }

    // ---------------------------------------------------------------- fail closed
    function test_blockFee_reverts() public {
        (PoolKey memory k, uint256 id, RegistryVerdict v) =
            _setup(type(ExitFeeHook).creationCode, abi.encode(PM, 500), FLAGS_FEE, false);
        assertEq(uint256(v), uint256(RegistryVerdict.BLOCK_FEE));
        vm.expectRevert(abi.encodeWithSelector(RevertFeeQuoterAdapter.Blocked.selector, k.toId(), RegistryVerdict.BLOCK_FEE));
        adapter.quoteProtocolFees(id, 1e18, 1e18);
    }

    function test_blockLock_reverts() public {
        (PoolKey memory k, uint256 id,) =
            _setup(type(ExitLockHook).creationCode, abi.encode(PM, type(uint256).max), FLAGS_LOCK, false);
        vm.expectRevert(abi.encodeWithSelector(RevertFeeQuoterAdapter.Blocked.selector, k.toId(), RegistryVerdict.BLOCK_LOCK));
        adapter.quoteProtocolFees(id, 1e18, 1e18);
    }

    function test_upgradeableHook_blockRisk_reverts() public {
        H5_HookImpl honest = new H5_HookImpl(PM, 0);
        (PoolKey memory k, uint256 id, RegistryVerdict v) =
            _setup(type(H5_HookProxy).creationCode, abi.encode(address(honest), address(this)), FLAGS_FEE, false);
        assertEq(uint256(v), uint256(RegistryVerdict.BLOCK_RISK));
        vm.expectRevert(abi.encodeWithSelector(RevertFeeQuoterAdapter.Blocked.selector, k.toId(), RegistryVerdict.BLOCK_RISK));
        adapter.quoteProtocolFees(id, 1e18, 1e18);
    }

    function test_neverRecorded_unverified() public {
        PoolKey memory k = _pool(_deployHook(type(NormalHook).creationCode, abi.encode(PM), FLAGS_NORMAL), false);
        uint256 id = _mint(k);
        vm.expectRevert(abi.encodeWithSelector(RevertFeeQuoterAdapter.Unverified.selector, k.toId()));
        adapter.quoteProtocolFees(id, 1e18, 1e18);
    }

    function test_stale_unverified_thenRecordRestores() public {
        (PoolKey memory k, uint256 id,) = _setup(type(NormalHook).creationCode, abi.encode(PM), FLAGS_NORMAL, false);
        adapter.quoteProtocolFees(id, 1, 1);
        vm.roll(block.number + MAX_AGE); // exactly at the window: still fresh
        adapter.quoteProtocolFees(id, 1, 1);
        vm.roll(block.number + 1);
        vm.expectRevert(abi.encodeWithSelector(RevertFeeQuoterAdapter.Unverified.selector, k.toId()));
        adapter.quoteProtocolFees(id, 1, 1);
        reg.recordCanonical(k); // anyone can refresh
        adapter.quoteProtocolFees(id, 1, 1);
    }

    function test_L7_adapterUsesItsOwnTighterWindow() public {
        (PoolKey memory k, uint256 id,) = _setup(type(NormalHook).creationCode, abi.encode(PM), FLAGS_NORMAL, false);
        RevertFeeQuoterAdapter strict = new RevertFeeQuoterAdapter(POSM, reg, 5);
        strict.quoteProtocolFees(id, 1, 1);
        vm.roll(block.number + 6);
        adapter.quoteProtocolFees(id, 1, 1); // the registry's default window (30) still serves this one
        vm.expectRevert(abi.encodeWithSelector(RevertFeeQuoterAdapter.Unverified.selector, k.toId()));
        strict.quoteProtocolFees(id, 1, 1); // the lender's own 5-block window does not
    }

    // ---- limit 8 (task 36): a quote that never reverts
    function test_L8_tryQuote_statuses_neverRevert() public {
        (PoolKey memory k, uint256 id,) = _setup(type(NormalHook).creationCode, abi.encode(PM), FLAGS_NORMAL, false);
        (uint8 st, RegistryVerdict v, uint256 o0,) = adapter.tryQuote(id, 1e18, 1e18);
        assertEq(st, 0);
        assertEq(uint256(v), uint256(RegistryVerdict.PASS));
        (uint256 q0,) = adapter.quoteProtocolFees(id, 1e18, 1e18);
        assertEq(o0, q0, "same numbers as the reverting quote");
        (st,,,) = adapter.tryQuote(POSM.nextTokenId() + 1000, 1, 1);
        assertEq(st, 1, "unknown position");
        vm.roll(block.number + MAX_AGE + 1);
        (st, v,,) = adapter.tryQuote(id, 1, 1);
        assertEq(st, 2, "stale");
        vm.expectRevert(abi.encodeWithSelector(RevertFeeQuoterAdapter.Unverified.selector, k.toId()));
        adapter.quoteProtocolFees(id, 1, 1); // the strict one still reverts
    }

    function test_L8_tryQuote_blocked() public {
        (, uint256 id,) = _setup(type(ExitFeeHook).creationCode, abi.encode(PM, 500), FLAGS_FEE, false);
        (uint8 st, RegistryVerdict v, uint256 o0, uint256 o1) = adapter.tryQuote(id, 1e18, 1e18);
        assertEq(st, 3);
        assertEq(uint256(v), uint256(RegistryVerdict.BLOCK_FEE));
        assertEq(o0 + o1, 0);
    }

    function test_H4_timeBomb_quoteFlipsToBlockedAfterReRecord() public {
        uint256 bomb = block.number + 10;
        (PoolKey memory k, uint256 id, RegistryVerdict v) =
            _setup(type(H4_TimeBomb).creationCode, abi.encode(PM, 500, bomb), FLAGS_FEE, false);
        assertEq(uint256(v), uint256(RegistryVerdict.PASS));
        adapter.quoteProtocolFees(id, 1e18, 1e18);
        vm.roll(bomb + 1);
        adapter.quoteProtocolFees(id, 1e18, 1e18); // stale-but-in-window PASS is still served: the stated limit
        reg.recordCanonical(k);
        vm.expectRevert(abi.encodeWithSelector(RevertFeeQuoterAdapter.Blocked.selector, k.toId(), RegistryVerdict.BLOCK_FEE));
        adapter.quoteProtocolFees(id, 1e18, 1e18);
    }

    // ---------------------------------------------------------------- positions
    function test_unknownPosition_reverts() public {
        uint256 unknown = POSM.nextTokenId() + 1000;
        vm.expectRevert(abi.encodeWithSelector(RevertFeeQuoterAdapter.UnknownPosition.selector, unknown));
        adapter.quoteProtocolFees(unknown, 1, 1);
        vm.expectRevert(abi.encodeWithSelector(RevertFeeQuoterAdapter.UnknownPosition.selector, 0));
        adapter.poolIdOf(0);
    }

    function test_poolIdOf_matchesKey() public {
        (PoolKey memory k, uint256 id,) = _setup(type(NormalHook).creationCode, abi.encode(PM), FLAGS_NORMAL, false);
        assertEq(PoolId.unwrap(adapter.poolIdOf(id)), PoolId.unwrap(k.toId()));
    }

    function test_samePoolTwoPositions_sameAnswer() public {
        (PoolKey memory k, uint256 a,) = _setup(type(ExitFeeHook).creationCode, abi.encode(PM, 1), FLAGS_FEE, false);
        uint256 b = _mint(k);
        (uint256 a0,) = adapter.quoteProtocolFees(a, 1e18, 0);
        (uint256 b0,) = adapter.quoteProtocolFees(b, 1e18, 0);
        assertEq(a0, b0);
        assertEq(a0, 1e14);
    }

    /// forge-config: default.fuzz.runs = 16
    function testFuzz_quote_isCeilOfMeasuredBps(uint128 g0, uint128 g1) public {
        (, uint256 id,) = _setup(type(ExitFeeHook).creationCode, abi.encode(PM, 1), FLAGS_FEE, false);
        (uint256 o0, uint256 o1) = adapter.quoteProtocolFees(id, g0, g1);
        assertEq(o0, (uint256(g0) + 9_999) / 10_000);
        assertEq(o1, (uint256(g1) + 9_999) / 10_000);
        assertLe(o0, g0);
        assertLe(o1, g1);
    }
}

interface ERC20Like {
    function approve(address, uint256) external returns (bool);
}
