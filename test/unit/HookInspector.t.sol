// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test, console2} from "forge-std/Test.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {HookMiner} from "@uniswap/v4-periphery/test/shared/HookMiner.sol";

import {HookInspector} from "../../src/inspector/HookInspector.sol";
import {Inspection, Tier} from "../../src/types/Inspection.sol";
import {NormalHook} from "../mocks/hooks/NormalHook.sol";
import {ExitFeeHook} from "../mocks/hooks/ExitFeeHook.sol";
import {ExitLockHook} from "../mocks/hooks/ExitLockHook.sol";
import {BurnOnlyLockHook} from "../mocks/hooks/BurnOnlyLockHook.sol";
import {H5_HookProxy, H5_HookImpl} from "../mocks/hooks/hostile/H5_UpgradeableHook.sol";
import {OwnedPausableHook, AccessControlledHook, ProbeGriefer} from "../mocks/inspector/AdminHooks.sol";

/// @notice HookInspector unit tests (no fork: hooks only need a PoolManager address, not its code).
contract HookInspectorTest is Test {
    HookInspector insp;
    IPoolManager constant PM = IPoolManager(address(0x5000));
    uint160 constant FEE_FLAGS = Hooks.AFTER_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG;
    bytes32 constant IMPL = 0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;
    bytes32 constant BEACON = 0xa3f0ad74e5423aebfd80d3ef4346578335a9a72aeaee59ff6cb3582b35133d50;

    function setUp() public {
        insp = new HookInspector();
    }

    function _deploy(bytes memory creation, bytes memory args, uint160 flags) internal returns (address hook) {
        (address expected, bytes32 salt) = HookMiner.find(address(this), flags, creation, args);
        bytes memory code = abi.encodePacked(creation, args);
        assembly {
            hook := create2(0, add(code, 0x20), mload(code), salt)
        }
        require(hook == expected && hook != address(0), "deploy");
    }

    /// @dev put raw runtime code at an address carrying `flags`.
    function _etch(bytes memory runtime, uint160 flags) internal returns (address a) {
        a = address(uint160(0xA11CE) << 20 | flags);
        vm.etch(a, runtime);
    }

    function _tier(address h) internal view returns (Tier) {
        return insp.inspect(h).tier;
    }

    // ---------------------------------------------------------------- test hooks from Section A
    function test_normal_isT1() public {
        address h = _deploy(type(NormalHook).creationCode, abi.encode(PM), Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG);
        Inspection memory r = insp.inspect(h);
        assertEq(uint256(r.tier), uint256(Tier.T1));
        assertTrue(r.liquidityCallbacks);
        assertFalse(r.returnDelta || r.upgradeable || r.delegatecallOp || r.hasOwner);
    }

    function test_exitFee_isT2_returnDelta() public {
        address h = _deploy(type(ExitFeeHook).creationCode, abi.encode(PM, 500), FEE_FLAGS);
        Inspection memory r = insp.inspect(h);
        assertEq(uint256(r.tier), uint256(Tier.T2));
        assertTrue(r.returnDelta);
        assertFalse(r.upgradeable);
    }

    function test_exitLock_isT1() public {
        address h = _deploy(type(ExitLockHook).creationCode, abi.encode(PM, type(uint256).max), Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG);
        assertEq(uint256(_tier(h)), uint256(Tier.T1), "lock is caught by the rehearsal, not the inspector");
    }

    function test_burnOnlyLock_isT1() public {
        address h = _deploy(type(BurnOnlyLockHook).creationCode, abi.encode(PM), Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG);
        assertEq(uint256(_tier(h)), uint256(Tier.T1));
    }

    // ---------------------------------------------------------------- H5 and other upgrade mechanisms
    function test_H5_proxy_isT3_blocked() public {
        H5_HookImpl impl = new H5_HookImpl(PM, 0);
        address proxy = _deploy(type(H5_HookProxy).creationCode, abi.encode(address(impl), address(this)), FEE_FLAGS);
        Inspection memory r = insp.inspect(proxy);
        assertEq(uint256(r.tier), uint256(Tier.T3));
        assertTrue(r.upgradeable);
        assertTrue(r.delegatecallOp, "DELEGATECALL found");
        assertTrue(r.eip1967Slot, "EIP-1967 slot constant found");
        assertFalse(insp.admits(r.tier, 0, 10_000), "T3 never admits, even with a zero haircut");
    }

    function test_eip1167Clone_isT3() public {
        bytes memory clone =
            abi.encodePacked(hex"363d3d373d3d3d363d73", address(0xBEEF), hex"5af43d82803e903d91602b57fd5bf3");
        Inspection memory r = insp.inspect(_etch(clone, Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG));
        assertTrue(r.eip1167Clone);
        assertTrue(r.delegatecallOp);
        assertEq(uint256(r.tier), uint256(Tier.T3));
    }

    function test_eip7702Delegation_isT3() public {
        Inspection memory r = insp.inspect(_etch(abi.encodePacked(hex"ef0100", address(0xBEEF)), Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG));
        assertTrue(r.eip7702Delegated);
        assertEq(uint256(r.tier), uint256(Tier.T3));
    }

    function test_callcode_isT3() public {
        Inspection memory r = insp.inspect(_etch(hex"6000f200", Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG));
        assertTrue(r.callcodeOp);
        assertEq(uint256(r.tier), uint256(Tier.T3));
    }

    function test_beaconSlot_isT3() public {
        Inspection memory r = insp.inspect(_etch(abi.encodePacked(hex"7f", BEACON, hex"5400"), Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG));
        assertTrue(r.eip1967Beacon);
        assertEq(uint256(r.tier), uint256(Tier.T3));
    }

    function test_implSlotPush32_isT3_evenWithoutDelegatecall() public {
        Inspection memory r = insp.inspect(_etch(abi.encodePacked(hex"7f", IMPL, hex"5400"), Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG));
        assertTrue(r.eip1967Slot);
        assertFalse(r.delegatecallOp);
        assertEq(uint256(r.tier), uint256(Tier.T3));
    }

    // ---------------------------------------------------------------- opcode walk correctness
    function test_f4InsidePushData_isNotDelegatecall() public {
        // PUSH2 0xf4f4, PUSH1 0xf4, STOP
        Inspection memory r = insp.inspect(_etch(hex"61f4f460f400", Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG));
        assertFalse(r.delegatecallOp);
        assertEq(uint256(r.tier), uint256(Tier.T1));
    }

    function test_f4AfterPushData_isDelegatecall() public {
        // PUSH1 0xaa, DELEGATECALL
        assertTrue(insp.inspect(_etch(hex"60aaf4", Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG)).delegatecallOp);
    }

    function test_slotConstantAsRawBytes_notFlaggedBySlotRule() public {
        // STOP then the constant as raw bytes (not a PUSH32 immediate): the slot rule doesn't fire.
        // (A proxy still needs DELEGATECALL, which the walk catches; see V-09.)
        Inspection memory r = insp.inspect(_etch(abi.encodePacked(hex"00", IMPL), Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG));
        assertFalse(r.eip1967Slot);
    }

    function test_truncatedPush32AtEnd_doesNotRevert() public {
        Inspection memory r = insp.inspect(_etch(hex"7f3608", Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG));
        assertFalse(r.eip1967Slot);
    }

    function testFuzz_inspectNeverReverts_andOpcodeHitsAreReal(bytes memory code) public {
        vm.assume(code.length > 0 && code.length <= 2048);
        vm.assume(code[0] != 0xef); // EIP-3541: can't exist on-chain
        Inspection memory r = insp.inspect(_etch(code, Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG));
        if (r.delegatecallOp) assertTrue(_hasByte(code, 0xf4));
        if (r.callcodeOp) assertTrue(_hasByte(code, 0xf2));
        if (!_hasByte(code, 0xf4) && !_hasByte(code, 0xf2) && !_hasByte(code, 0x7f) && !_hasByte(code, 0x36)) {
            assertFalse(r.upgradeable);
        }
    }

    function _hasByte(bytes memory b, bytes1 x) internal pure returns (bool) {
        for (uint256 i; i < b.length; i++) if (b[i] == x) return true;
        return false;
    }

    // ---------------------------------------------------------------- admin probes (heuristic)
    function test_ownedHook_isT2() public {
        address h = _deploy(type(OwnedPausableHook).creationCode, abi.encode(PM, address(0xA0)), Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG);
        Inspection memory r = insp.inspect(h);
        assertTrue(r.hasOwner);
        assertEq(r.owner, address(0xA0));
        assertEq(uint256(r.tier), uint256(Tier.T2));
    }

    function test_renouncedOwner_noSignal() public {
        address h = _deploy(type(OwnedPausableHook).creationCode, abi.encode(PM, address(0)), Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG);
        Inspection memory r = insp.inspect(h);
        assertFalse(r.hasOwner);
        assertEq(uint256(r.tier), uint256(Tier.T1));
    }

    function test_accessControlHook_isT2() public {
        address h = _deploy(type(AccessControlledHook).creationCode, abi.encode(PM), Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG);
        Inspection memory r = insp.inspect(h);
        assertTrue(r.accessControl);
        assertEq(uint256(r.tier), uint256(Tier.T2));
    }

    function test_probeGasBurner_bounded() public {
        address g = address(new ProbeGriefer(false));
        address h = _etch(g.code, Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG);
        uint256 g0 = gasleft();
        Inspection memory r = insp.inspect(h);
        uint256 used = g0 - gasleft();
        console2.log("inspect gas with gas-burning probes", used);
        assertFalse(r.hasOwner || r.accessControl);
        assertLt(used, 2 * 30_000 + 60_000, "probes capped at PROBE_GAS each");
    }

    function test_probeReturndataBomb_bounded() public {
        // immutables live in code: etch the bomb variant's runtime
        address g = address(new ProbeGriefer(true));
        Inspection memory r = insp.inspect(_etch(g.code, Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG));
        assertFalse(r.hasOwner, "non-32-byte answer ignored");
    }

    // ---------------------------------------------------------------- T0, unknown, size limit, gas
    function test_noHook_isT0() public view {
        assertEq(uint256(_tier(address(0))), uint256(Tier.T0));
    }

    function test_swapOnlyHook_isT0() public {
        assertEq(uint256(_tier(_etch(hex"00", Hooks.BEFORE_SWAP_FLAG))), uint256(Tier.T0));
    }

    function test_noCode_isT3() public view {
        Inspection memory r = insp.inspect(address(uint160(0xDEAD) << 20 | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG));
        assertTrue(r.noCode);
        assertEq(uint256(r.tier), uint256(Tier.T3));
    }

    function test_codeTooLarge_isT3() public {
        Inspection memory r = insp.inspect(_etch(new bytes(24_577), Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG));
        assertTrue(r.codeTooLarge);
        assertEq(uint256(r.tier), uint256(Tier.T3));
    }

    function _gasOf(bytes memory code) internal returns (uint256 used, Inspection memory r) {
        address h = _etch(code, Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG);
        uint256 g0 = gasleft();
        r = insp.inspect(h);
        used = g0 - gasleft();
    }

    function _fill(uint256 n, bytes memory pattern) internal pure returns (bytes memory code) {
        code = new bytes(n);
        for (uint256 i; i < n; i++) code[i] = pattern[i % pattern.length];
    }

    /// @dev first-scan gas for the nastiest inputs we could build. The scan is a one-time cost per codehash (cached).
    function test_scanGas_adversarialPatterns() public {
        string[6] memory names = ["all JUMPDEST", "all STOP", "PUSH1 JUMPDEST", "STOP JUMPDEST", "JUMPDEST DELEGATECALL", "PUSH1 0xf4"];
        bytes[6] memory pats = [bytes(hex"5b"), bytes(hex"00"), bytes(hex"605b"), bytes(hex"005b"), bytes(hex"5bf4"), bytes(hex"60f4")];
        uint256 worst;
        for (uint256 i; i < 6; i++) {
            (uint256 used,) = _gasOf(_fill(24_576, pats[i]));
            console2.log(names[i], used);
            if (used > worst) worst = used;
        }
        console2.log("worst first-scan gas", worst);
        assertLt(worst, 8_000_000, "first-scan gas bounded");
    }

    /// @dev adversarial worst case: every byte a single-byte opcode >= 0x80 (DUP1), defeating the word fast path.
    function test_scanGas_adversarialMaxSize() public {
        bytes memory code = new bytes(24_576);
        for (uint256 i; i < code.length; i++) code[i] = 0x80;
        address h = _etch(code, Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG);
        uint256 g0 = gasleft();
        Inspection memory r = insp.inspect(h);
        uint256 used = g0 - gasleft();
        console2.log("inspect gas, 24,576-byte adversarial (all DUP1)", used);
        assertFalse(r.upgradeable);
        assertLt(used, 2_500_000, "scan gas bounded");
    }

    /// @dev differential check of the optimised walk against a plain Solidity reference walk.
    function testFuzz_scanMatchesReference(bytes memory code) public {
        vm.assume(code.length > 0 && code.length <= 1024 && code[0] != 0xef);
        Inspection memory r = insp.inspect(_etch(code, Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG));
        (bool dc, bool cc, bool slot) = _refScan(code);
        assertEq(r.delegatecallOp, dc, "delegatecall");
        assertEq(r.callcodeOp, cc, "callcode");
        assertEq(r.eip1967Slot, slot, "slot");
    }

    function testFuzz_scanMatchesReference_pushHeavy(uint256 seed) public {
        // build code dense in PUSHn, 0xf4 and PUSH32 slot constants to exercise word-crossing immediates
        bytes memory code = new bytes(600);
        for (uint256 i; i < code.length; i++) {
            uint256 x = uint256(keccak256(abi.encode(seed, i))) % 6;
            code[i] = x == 0 ? bytes1(0xf4) : x == 1 ? bytes1(uint8(0x60 + (seed % 32 + i) % 32)) : x == 2 ? bytes1(0x5b) : x == 3 ? bytes1(0x80) : x == 4 ? bytes1(0x7f) : bytes1(0x36);
        }
        if (seed % 3 == 0) {
            // splice a PUSH32 IMPL somewhere
            uint256 at = seed % 500;
            code[at] = 0x7f;
            for (uint256 j; j < 32; j++) code[at + 1 + j] = IMPL[j];
        }
        if (code[0] == 0xef) code[0] = 0x00;
        Inspection memory r = insp.inspect(_etch(code, Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG));
        (bool dc, bool cc, bool slot) = _refScan(code);
        assertEq(r.delegatecallOp, dc);
        assertEq(r.callcodeOp, cc);
        assertEq(r.eip1967Slot, slot);
    }

    function _refScan(bytes memory c) internal pure returns (bool dc, bool cc, bool slot) {
        uint256 i;
        bool live = true;
        while (i < c.length) {
            uint8 op = uint8(c[i]);
            if (op >= 0x60 && op <= 0x7f) {
                if (op == 0x7f) {
                    bytes32 w;
                    for (uint256 j; j < 32; j++) {
                        bytes1 b = i + 1 + j < c.length ? c[i + 1 + j] : bytes1(0);
                        w |= bytes32(b) >> (8 * j);
                    }
                    if (w == IMPL || w == 0xb53127684a568b3173ae13b9f8a6016e243e63b6e8ee1178d6a717850b5d6103
                        || w == 0x7050c9e0f4ca769c69bd3a8ef740bc37934f8e2c036e5a723fd8ee048ed3f8c3) slot = true;
                }
                i += op - 0x5f + 1;
                continue;
            }
            if (op == 0x5b) live = true;
            if (op == 0x00 || op == 0x56 || op == 0xf3 || op == 0xfd || op == 0xfe || op == 0xff) live = false;
            if (live && op == 0xf4) dc = true;
            if (live && op == 0xf2) cc = true;
            i++;
        }
    }

    // ---------------------------------------------------------------- liveness: dead data is not code
    function test_f4AfterTerminator_isDeadData() public {
        // STOP, DELEGATECALL: the DELEGATECALL can never execute
        assertFalse(insp.inspect(_etch(hex"00f4", Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG)).delegatecallOp);
        // REVERT then data bytes (what Solidity appends after the last revert): ignored
        assertFalse(insp.inspect(_etch(hex"5f5ffdfef4f2f4", Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG)).delegatecallOp);
        assertFalse(insp.inspect(_etch(hex"5f5ffdfef4f2f4", Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG)).callcodeOp);
    }

    function test_f4AfterJumpdest_isLive() public {
        // STOP, JUMPDEST, DELEGATECALL: reachable by a jump to the JUMPDEST
        assertTrue(insp.inspect(_etch(hex"005bf4", Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG)).delegatecallOp);
        // a JUMPDEST hidden inside PUSH data is not a valid destination
        assertFalse(insp.inspect(_etch(hex"00605bf4", Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG)).delegatecallOp);
        // JUMPI is not a terminator: falls through
        assertTrue(insp.inspect(_etch(hex"57f4", Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG)).delegatecallOp);
        // JUMP is
        assertFalse(insp.inspect(_etch(hex"56f4", Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG)).delegatecallOp);
    }

    function test_hiddenAfterInvalid_butReachableByJumpdest_stillCaught() public {
        // the evasion attempt: park a DELEGATECALL after INVALID behind a JUMPDEST. Must still be a hit.
        assertTrue(insp.inspect(_etch(hex"fe5bf4", Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG)).delegatecallOp);
        // and a proxy built this way is still T3
        assertEq(uint256(insp.inspect(_etch(hex"6000fe5bf4", Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG)).tier), uint256(Tier.T3));
    }

    // ---------------------------------------------------------------- tier / gate rules
    function test_admits() public view {
        assertTrue(insp.admits(Tier.T0, 0, 0));
        assertTrue(insp.admits(Tier.T1, 0, 0));
        assertTrue(insp.admits(Tier.T2, 50, 50));
        assertFalse(insp.admits(Tier.T2, 51, 50));
        assertFalse(insp.admits(Tier.T3, 0, type(uint256).max));
    }
}
