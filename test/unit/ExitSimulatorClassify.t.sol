// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {ExitSimulator} from "../../src/simulator/ExitSimulator.sol";
import {ExitReport, Verdict} from "../../src/types/ExitReport.sol";

/// @notice Pure verdict logic; no fork needed.
contract ExitSimulatorClassifyTest is Test {
    ExitSimulator sim;

    function setUp() public {
        sim = new ExitSimulator(IPoolManager(address(1)), IPositionManager(address(2)), 3_000_000);
    }

    function _r(uint256 added, uint256 returned) internal pure returns (ExitReport memory r) {
        r.added0 = added;
        r.returned0 = returned;
        r.haircut0 = added > returned ? added - returned : 0;
    }

    /// @dev ExitRehearsal copies the report as REPORT_WORDS raw words instead of using the ABI coder. This fails if a
    /// field is added, removed or made dynamic without updating that constant.
    function test_reportIsExactly26StaticWords() public pure {
        ExitReport memory r;
        assertEq(abi.encode(r).length, 26 * 32);
    }

    function test_constructorRejectsZero() public {
        vm.expectRevert(ExitSimulator.ZeroAddress.selector);
        new ExitSimulator(IPoolManager(address(0)), IPositionManager(address(2)), 1);
        vm.expectRevert(ExitSimulator.ZeroAddress.selector);
        new ExitSimulator(IPoolManager(address(1)), IPositionManager(address(0)), 1);
        vm.expectRevert(ExitSimulator.ZeroAddress.selector);
        new ExitSimulator(IPoolManager(address(1)), IPositionManager(address(2)), 0);
    }

    function test_roundingWeiIsPass() public view {
        assertEq(uint256(sim.classify(_r(1e18, 1e18 - 1), 0)), uint256(Verdict.PASS));
        assertEq(uint256(sim.classify(_r(1e18, 1e18 - 2), 0)), uint256(Verdict.PASS));
        assertEq(uint256(sim.classify(_r(1e18, 1e18 - 3), 0)), uint256(Verdict.BLOCK_FEE));
    }

    function test_failureFlagsDominate() public view {
        ExitReport memory r = _r(1e18, 1e18);
        r.removeReverted = true;
        assertEq(uint256(sim.classify(r, 1)), uint256(Verdict.BLOCK_LOCK));
        r.addReverted = true;
        assertEq(uint256(sim.classify(r, 1)), uint256(Verdict.BLOCK_ADD));
        r.outOfGas = true;
        assertEq(uint256(sim.classify(r, 1)), uint256(Verdict.BLOCK_FAILED));
        r.outOfGas = false;
        r.returndataTruncated = true;
        assertEq(uint256(sim.classify(r, 1)), uint256(Verdict.BLOCK_FAILED));
    }

    /// @dev a haircut above the tolerance is always blocked; at or below it passes; tolerance is monotonic.
    function testFuzz_toleranceBoundary(uint128 added, uint16 haircutBps, uint16 tolBps) public view {
        added = uint128(bound(added, 1e6, type(uint120).max));
        haircutBps = uint16(bound(haircutBps, 0, 10_000));
        uint256 haircut = (uint256(added) * haircutBps) / 10_000;
        ExitReport memory r = _r(added, added - haircut);
        Verdict v = sim.classify(r, tolBps);
        uint256 tol = (uint256(added) * tolBps) / 10_000;
        if (tol < 2) tol = 2;
        assertEq(uint256(v), haircut > tol ? uint256(Verdict.BLOCK_FEE) : uint256(Verdict.PASS));
        // a looser tolerance never turns a PASS into a BLOCK
        if (v == Verdict.PASS) assertEq(uint256(sim.classify(r, uint256(tolBps) + 1)), uint256(Verdict.PASS));
    }

    function testFuzz_eitherTokenTriggers(uint128 added, uint128 returned) public view {
        added = uint128(bound(added, 1e9, type(uint120).max));
        returned = uint128(bound(returned, 0, added));
        ExitReport memory r;
        r.added1 = added;
        r.returned1 = returned;
        r.haircut1 = added - returned;
        Verdict v = sim.classify(r, 1);
        uint256 tol = (uint256(added) * 1) / 10_000;
        if (tol < 2) tol = 2;
        assertEq(uint256(v), (added - returned) > tol ? uint256(Verdict.BLOCK_FEE) : uint256(Verdict.PASS));
    }
}
