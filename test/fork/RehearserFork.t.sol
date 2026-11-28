// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";

import {ForkBase, ForkToken} from "./ForkBase.sol";
import {ExitSimulator} from "../../src/simulator/ExitSimulator.sol";
import {ExitReport, Verdict, Path, ExitPath, RehearseParams} from "../../src/types/ExitReport.sol";
import {H2_LockerAware} from "../mocks/hooks/hostile/H2_LockerAware.sol";
import {H12_PullsFromActor} from "../mocks/hooks/hostile/H12_PullsFromActor.sol";

/// @notice Limits L5 + L10 (tasks 33, 38): the public simulator rehearses from a fresh one-off, funded actor.
contract RehearserForkTest is ForkBase {
    ExitSimulator sim;

    function setUp() public {
        _forkSetUp();
        sim = new ExitSimulator(PM, POSM, 3_000_000);
    }

    function _p(PoolKey memory k) internal pure returns (RehearseParams memory) {
        return RehearseParams({key: k, tickLower: -1200, tickUpper: 1200, liquidity: 1e18, hookData: ""});
    }

    function test_L5_simulatorWhitelist_noLongerWorks() public {
        // H2 is honest only to the known public simulator address. Before L5 this PASSed; now the actor is a
        // fresh one-off clone nobody could whitelist, so the 5% exit charge is seen.
        address h = _deployHook(type(H2_LockerAware).creationCode, abi.encode(PM, 500, address(sim)), FLAGS_FEE);
        ExitReport memory r = sim.rehearse(_p(_pool(h, false)), Path.POSITION_MANAGER, ExitPath.DECREASE);
        assertEq(uint256(r.verdict), uint256(Verdict.BLOCK_FEE), "whitelisting the simulator address does not help");
        assertApproxEqAbs(r.haircutBps, 500, 5);
    }

    function test_L5_everyRehearsalUsesAFreshActor_andLeavesNothingBehind() public {
        address h = _deployHook(type(H2_LockerAware).creationCode, abi.encode(PM, 0, address(0)), FLAGS_FEE);
        PoolKey memory k = _pool(h, false);
        uint256 pmA = tokenA.balanceOf(address(PM));
        uint256 nextId = POSM.nextTokenId();
        sim.rehearse(_p(k), Path.POSITION_MANAGER, ExitPath.DECREASE);
        sim.rehearse(_p(k), Path.POSITION_MANAGER, ExitPath.DECREASE);
        assertEq(tokenA.balanceOf(address(PM)), pmA, "no tokens moved");
        assertEq(POSM.nextTokenId(), nextId, "no position persisted");
    }

    function test_L10_hookThatPullsTokensFromActor_isRehearsedFunded() public {
        // the PoolManager must hold the token for the borrow (any live pool does); donate some in this test
        ForkToken(address(tokenA)).mint(address(PM), 1_000e18);
        ForkToken(address(tokenB)).mint(address(PM), 1_000e18);
        address h = _deployHook(type(H12_PullsFromActor).creationCode, abi.encode(PM, 5e18), Hooks.BEFORE_ADD_LIQUIDITY_FLAG);
        ExitReport memory r = sim.rehearse(_p(_pool(h, false)), Path.POSITION_MANAGER, ExitPath.DECREASE);
        assertEq(uint256(r.verdict), uint256(Verdict.PASS), "the pull succeeded: the actor was funded and had approved the hook");
        assertEq(tokenA.balanceOf(h), 0, "the pull was reverted with the rehearsal");
    }

    function test_L10_withoutLiquidityInPoolManager_pullHookCannotBeFunded_blocksSafely() public {
        // stated limit: the borrow is capped by what the PoolManager holds of the token
        address h = _deployHook(type(H12_PullsFromActor).creationCode, abi.encode(PM, 5e18), Hooks.BEFORE_ADD_LIQUIDITY_FLAG);
        ExitReport memory r = sim.rehearse(_p(_pool(h, false)), Path.POSITION_MANAGER, ExitPath.DECREASE);
        assertEq(uint256(r.verdict), uint256(Verdict.BLOCK_ADD), "unfundable pull reads as BLOCK_ADD: the safe side");
    }
}
