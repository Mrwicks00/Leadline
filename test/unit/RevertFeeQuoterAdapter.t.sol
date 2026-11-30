// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {RevertFeeQuoterAdapter} from "../../src/adapters/RevertFeeQuoterAdapter.sol";
import {VerdictRegistry} from "../../src/registry/VerdictRegistry.sol";
import {ExitSimulator} from "../../src/simulator/ExitSimulator.sol";
import {HookInspector} from "../../src/inspector/HookInspector.sol";

/// @notice Pure adapter logic; no fork.
contract RevertFeeQuoterAdapterUnitTest is Test {
    RevertFeeQuoterAdapter adapter;

    function setUp() public {
        ExitSimulator sim = new ExitSimulator(IPoolManager(address(1)), IPositionManager(address(2)), 3_000_000);
        VerdictRegistry reg = new VerdictRegistry(sim, new HookInspector(), 30, 1, 50);
        adapter = new RevertFeeQuoterAdapter(IPositionManager(address(2)), reg, 30);
    }

    function test_constructorRejectsZero() public {
        VerdictRegistry reg = adapter.registry(); // read first: expectRevert must apply to the constructor call
        vm.expectRevert(RevertFeeQuoterAdapter.ZeroAddress.selector);
        new RevertFeeQuoterAdapter(IPositionManager(address(0)), reg, 30);
        vm.expectRevert(RevertFeeQuoterAdapter.ZeroAddress.selector);
        new RevertFeeQuoterAdapter(IPositionManager(address(2)), VerdictRegistry(address(0)), 30);
    }

    function test_owedFor_examples() public view {
        assertEq(adapter.owedFor(0, 500), 0);
        assertEq(adapter.owedFor(1e18, 0), 0);
        assertEq(adapter.owedFor(1e18, 500), 5e16);
        assertEq(adapter.owedFor(1, 1), 1, "rounds up: never under-reports owed fees");
        assertEq(adapter.owedFor(10_000, 1), 1);
        assertEq(adapter.owedFor(10_001, 1), 2);
        assertEq(adapter.owedFor(7, 10_000), 7, "100% takes everything");
    }

    /// @dev owed is ceil(gross*bps/1e4), never above gross for bps <= 10_000, monotonic in both arguments.
    function testFuzz_owedFor(uint128 gross, uint16 bpsRaw) public view {
        uint256 bps = bound(bpsRaw, 0, 10_000);
        uint256 owed = adapter.owedFor(gross, bps);
        assertLe(owed, gross);
        assertGe(owed * 10_000, uint256(gross) * bps, "never under");
        assertLt(owed * 10_000, uint256(gross) * bps + 10_000, "at most one unit over");
        if (bps < 10_000) assertLe(owed, adapter.owedFor(gross, bps + 1));
        if (gross < type(uint128).max) assertLe(owed, adapter.owedFor(uint256(gross) + 1, bps));
    }

    function test_L7_adapterWindowBounds() public {
        VerdictRegistry reg = adapter.registry();
        vm.expectRevert(RevertFeeQuoterAdapter.InvalidConfig.selector);
        new RevertFeeQuoterAdapter(IPositionManager(address(2)), reg, 0);
        vm.expectRevert(RevertFeeQuoterAdapter.InvalidConfig.selector);
        new RevertFeeQuoterAdapter(IPositionManager(address(2)), reg, 301);
    }
}
