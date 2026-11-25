// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {Inspection, Tier} from "../types/Inspection.sol";

/// @title HookInspector
/// @notice Static, on-chain inspection of a v4 hook: permission flags from the address bits, an opcode-level
/// bytecode scan for upgrade mechanisms, and best-effort admin probes. Output is a risk tier.
/// Upgrade detection is deliberately over-inclusive (DECISIONS 2026-11-20): any hit => upgradeable => T3 =>
/// BLOCK by default. False positives are acceptable; false negatives are what the scan is built to avoid.
/// What it cannot see is listed in docs/VERIFY.md V-09 and docs/THREAT_MODEL.md.
contract HookInspector {
    /// @notice EIP-170 runtime limit. Larger code (chains without the limit) is not scanned and is tier T3.
    uint256 public constant MAX_SCAN_SIZE = 24_576;
    /// @notice Gas forwarded to each admin probe. A probe that needs more is simply treated as "no signal".
    uint256 public constant PROBE_GAS = 30_000;

    bytes32 internal constant EIP1967_IMPL = 0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;
    bytes32 internal constant EIP1967_ADMIN = 0xb53127684a568b3173ae13b9f8a6016e243e63b6e8ee1178d6a717850b5d6103;
    bytes32 internal constant EIP1967_BEACON = 0xa3f0ad74e5423aebfd80d3ef4346578335a9a72aeaee59ff6cb3582b35133d50;
    bytes32 internal constant ZOS_IMPL = 0x7050c9e0f4ca769c69bd3a8ef740bc37934f8e2c036e5a723fd8ee048ed3f8c3;

    // byte-replicated masks for the word-level (SWAR) fast path
    uint256 internal constant M_01 = 0x0101010101010101010101010101010101010101010101010101010101010101;
    uint256 internal constant M_80 = 0x8080808080808080808080808080808080808080808080808080808080808080;
    uint256 internal constant M_E0 = 0xe0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0e0;
    uint256 internal constant M_60 = 0x6060606060606060606060606060606060606060606060606060606060606060;
    uint256 internal constant M_F4 = 0xf4f4f4f4f4f4f4f4f4f4f4f4f4f4f4f4f4f4f4f4f4f4f4f4f4f4f4f4f4f4f4f4;
    uint256 internal constant M_00 = 0;
    uint256 internal constant M_5B = 0x5b5b5b5b5b5b5b5b5b5b5b5b5b5b5b5b5b5b5b5b5b5b5b5b5b5b5b5b5b5b5b5b;
    uint256 internal constant M_56 = 0x5656565656565656565656565656565656565656565656565656565656565656;
    uint256 internal constant M_F3 = 0xf3f3f3f3f3f3f3f3f3f3f3f3f3f3f3f3f3f3f3f3f3f3f3f3f3f3f3f3f3f3f3f3;
    uint256 internal constant M_FD = 0xfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdfdfd;
    uint256 internal constant M_FE = 0xfefefefefefefefefefefefefefefefefefefefefefefefefefefefefefefefe;
    uint256 internal constant M_FF = 0xffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff;
    uint256 internal constant M_F2 = 0xf2f2f2f2f2f2f2f2f2f2f2f2f2f2f2f2f2f2f2f2f2f2f2f2f2f2f2f2f2f2f2f2;

    /// @notice Bytecode scan results keyed by codehash. Same codehash => same bytes => same result, so the cache is
    /// sound and can't be poisoned (this contract computes every entry itself). Admin probes are never cached.
    struct CodeScan {
        bool scanned;
        bool delegatecallOp;
        bool callcodeOp;
        bool eip1967Slot;
        bool eip1967Beacon;
        bool eip1167Clone;
        bool eip7702Delegated;
    }

    mapping(bytes32 codeHash => CodeScan) public scanOf;

    event CodeScanned(bytes32 indexed codeHash, address indexed hook, bool upgradeSignal);

    uint160 internal constant LIQUIDITY_FLAGS = Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.AFTER_ADD_LIQUIDITY_FLAG
        | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG
        | Hooks.AFTER_ADD_LIQUIDITY_RETURNS_DELTA_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG;
    uint160 internal constant RETURN_DELTA_FLAGS =
        Hooks.AFTER_ADD_LIQUIDITY_RETURNS_DELTA_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG;

    /// @notice Inspect `hook` (view). Uses the codehash cache when present, otherwise scans in memory without storing.
    /// `address(0)` (no hook) is T0.
    function inspect(address hook) public view returns (Inspection memory r) {
        r = _inspectStatic(hook);
        if (r.hook == address(0) || r.noCode || r.codeTooLarge) return _finish(hook, r);
        CodeScan memory c = scanOf[r.codeHash];
        if (!c.scanned) c = _scan(hook, r.codeSize);
        _apply(r, c);
        return _finish(hook, r);
    }

    /// @notice Same as `inspect`, but stores the bytecode scan by codehash so later inspections of any contract with
    /// this exact code cost one SLOAD instead of a full scan. Permissionless.
    function inspectAndCache(address hook) external returns (Inspection memory r) {
        r = _inspectStatic(hook);
        if (r.hook == address(0) || r.noCode || r.codeTooLarge) return _finish(hook, r);
        CodeScan memory c = scanOf[r.codeHash];
        if (!c.scanned) {
            c = _scan(hook, r.codeSize);
            scanOf[r.codeHash] = c;
            emit CodeScanned(
                r.codeHash,
                hook,
                c.delegatecallOp || c.callcodeOp || c.eip1967Slot || c.eip1967Beacon || c.eip1167Clone
                    || c.eip7702Delegated
            );
        }
        _apply(r, c);
        return _finish(hook, r);
    }

    function _inspectStatic(address hook) private view returns (Inspection memory r) {
        r.hook = hook;
        if (hook == address(0)) return r;
        uint160 bits = uint160(hook) & Hooks.ALL_HOOK_MASK;
        r.flags = uint16(bits);
        r.liquidityCallbacks = bits & LIQUIDITY_FLAGS != 0;
        r.returnDelta = bits & RETURN_DELTA_FLAGS != 0;
        r.codeSize = hook.code.length;
        r.codeHash = hook.codehash;
        if (r.codeSize == 0) r.noCode = true;
        else if (r.codeSize > MAX_SCAN_SIZE) r.codeTooLarge = true;
    }

    function _apply(Inspection memory r, CodeScan memory c) private pure {
        r.delegatecallOp = c.delegatecallOp;
        r.callcodeOp = c.callcodeOp;
        r.eip1967Slot = c.eip1967Slot;
        r.eip1967Beacon = c.eip1967Beacon;
        r.eip1167Clone = c.eip1167Clone;
        r.eip7702Delegated = c.eip7702Delegated;
    }

    function _finish(address hook, Inspection memory r) private view returns (Inspection memory) {
        if (hook != address(0)) _probeAdmin(hook, r);
        r.upgradeable = r.noCode || r.codeTooLarge || r.delegatecallOp || r.callcodeOp || r.eip1967Slot
            || r.eip1967Beacon || r.eip1167Clone || r.eip7702Delegated;
        r.tier = tierOf(r);
        return r;
    }

    /// @notice Tier rules (ARCHITECTURE §5).
    function tierOf(Inspection memory r) public pure returns (Tier) {
        if (r.hook == address(0)) return Tier.T0;
        if (r.upgradeable) return Tier.T3;
        if (!r.liquidityCallbacks) return Tier.T0;
        if (r.returnDelta || r.hasOwner || r.accessControl) return Tier.T2;
        return Tier.T1;
    }

    /// @notice Gate rule for a tier, given a rehearsal that already returned PASS at the caller's tolerance.
    /// T3 never admits (curator can't override). T2 admits only if the measured haircut is within `capBps`.
    function admits(Tier tier, uint256 haircutBps, uint256 capBps) external pure returns (bool) {
        if (tier == Tier.T3) return false;
        if (tier == Tier.T2) return haircutBps <= capBps;
        return true;
    }

    // ---------------------------------------------------------------- bytecode scan
    /// @dev Walks the runtime code exactly as the EVM's JUMPDEST analysis does (skip PUSH1..PUSH32 immediates), so
    /// every executable DELEGATECALL / CALLCODE is seen and bytes inside PUSH data are not. Execution can only start
    /// at offset 0 or at a JUMPDEST found by that same walk, so no executable opcode is hidden from it. Trailing
    /// metadata is walked too and may produce false positives, which are accepted.
    function _scan(address hook, uint256 size) private view returns (CodeScan memory c) {
        bool dc;
        bool cc;
        bool slot;
        bool beacon;
        bytes32 head;
        assembly ("memory-safe") {
            // some byte of (w xor mask) is zero  <=>  some byte of w equals the byte replicated in mask
            function HAS_ZERO(w_, mask_) -> r {
                let x := xor(w_, mask_)
                r := and(and(sub(x, M_01), not(x)), M_80)
            }
            let ptr := mload(0x40)
            extcodecopy(hook, ptr, 0, size)
            // zero 96 bytes past the end: the last word read and a PUSH32 immediate read near the end see zeros (STOPs)
            mstore(add(ptr, size), 0)
            mstore(add(ptr, add(size, 0x20)), 0)
            mstore(add(ptr, add(size, 0x40)), 0)
            head := mload(ptr)
            let p := ptr
            let end := add(ptr, size)
            // `live`: can execution reach the current instruction? True at offset 0 and after any JUMPDEST; false after
            // an opcode that ends straight-line flow (STOP, JUMP, RETURN, REVERT, INVALID, SELFDESTRUCT). A DELEGATECALL
            // or CALLCODE that is not live can never run (it is compiler data after the last terminator), so it is
            // ignored; one that is live is a hit. Sound: an executed instruction is reached from offset 0 or from a jump
            // to a JUMPDEST, with no terminator in between.
            let live := 1
            for {} lt(p, end) {} {
                let w := mload(p)
                // Fast paths (SWAR, exact). hasZeroByte(v) = (v - 0x0101..) & ~v & 0x8080.. is exact for "some byte of v
                // is 0", so HAS_ZERO(w, mask) is exact for "some byte of w equals the byte replicated in mask".
                // A word with no PUSH byte (top 3 bits 011) and no terminator stays aligned and can only turn `live` ON
                // (via a JUMPDEST). Then:
                //   - no 0xf4/0xf2 in the word: just apply the JUMPDEST effect and skip the word;
                //   - 0xf4/0xf2 present but no JUMPDEST: they are hits iff `live` (unchanged through the word).
                // Anything else goes to the byte walk below.
                {
                    let jd := HAS_ZERO(w, M_5B)
                    if iszero(
                        or(
                            or(
                                or(HAS_ZERO(and(w, M_E0), M_60), HAS_ZERO(w, M_00)),
                                or(HAS_ZERO(w, M_56), HAS_ZERO(w, M_F3))
                            ),
                            or(HAS_ZERO(w, M_FD), or(HAS_ZERO(w, M_FE), HAS_ZERO(w, M_FF)))
                        )
                    ) {
                        let f4 := HAS_ZERO(w, M_F4)
                        let f2 := HAS_ZERO(w, M_F2)
                        if iszero(or(f4, f2)) {
                            if jd { live := 1 }
                            p := add(p, 0x20)
                            continue
                        }
                        if iszero(jd) {
                            if live {
                                if f4 { dc := 1 }
                                if f2 { cc := 1 }
                            }
                            p := add(p, 0x20)
                            continue
                        }
                    }
                }
                // Slow path: walk this word's bytes from the register; a PUSH immediate may run past the word, in
                // which case k > 32 and p carries the remainder into the next iteration.
                let k := 0
                for {} lt(k, 32) {} {
                    let op := byte(k, w)
                    k := add(k, 1)
                    if and(gt(op, 0x5f), lt(op, 0x80)) {
                        // PUSH1 (0x60) .. PUSH32 (0x7f): check PUSH32 immediates, then skip the immediate
                        if eq(op, 0x7f) {
                            let imm := mload(add(p, k))
                            if or(eq(imm, EIP1967_IMPL), or(eq(imm, EIP1967_ADMIN), eq(imm, ZOS_IMPL))) { slot := 1 }
                            if eq(imm, EIP1967_BEACON) { beacon := 1 }
                        }
                        k := add(k, sub(op, 0x5f))
                        continue
                    }
                    if eq(op, 0x5b) { live := 1 }
                    if or(or(or(iszero(op), eq(op, 0x56)), or(eq(op, 0xf3), eq(op, 0xfd))), or(eq(op, 0xfe), eq(op, 0xff))) {
                        live := 0
                    }
                    if live {
                        if eq(op, 0xf4) { dc := 1 }
                        if eq(op, 0xf2) { cc := 1 }
                    }
                }
                p := add(p, k)
            }
            // memory is scratch only; free pointer is not advanced
        }
        c.scanned = true;
        c.delegatecallOp = dc;
        c.callcodeOp = cc;
        c.eip1967Slot = slot;
        c.eip1967Beacon = beacon;
        // EIP-1167: 363d3d373d3d3d363d (9 bytes; then PUSHn <address> for any address length)
        c.eip1167Clone = size >= 9 && bytes9(head) == bytes9(0x363d3d373d3d3d363d);
        // EIP-7702 delegation designator: exactly 0xef0100 || 20-byte address
        c.eip7702Delegated = size == 23 && bytes3(head) == bytes3(0xef0100);
    }

    // ---------------------------------------------------------------- admin probes (heuristic)
    function _probeAdmin(address hook, Inspection memory r) private view {
        if (r.noCode) return;
        (bool ok, uint256 word) = _probe(hook, abi.encodeWithSignature("owner()"));
        if (ok && word != 0 && word >> 160 == 0) {
            r.hasOwner = true;
            r.owner = address(uint160(word));
        }
        (ok, word) = _probe(hook, abi.encodeWithSignature("supportsInterface(bytes4)", type(IAccessControl).interfaceId));
        r.accessControl = ok && word == 1;
    }

    /// @dev staticcall with a gas cap; accepts exactly one 32-byte word back, copies nothing else.
    function _probe(address target, bytes memory data) private view returns (bool ok, uint256 word) {
        uint256 g = PROBE_GAS;
        assembly ("memory-safe") {
            ok := staticcall(g, target, add(data, 0x20), mload(data), 0, 0)
            if iszero(eq(returndatasize(), 0x20)) { ok := 0 }
            if ok {
                returndatacopy(0, 0, 0x20)
                word := mload(0)
            }
        }
    }
}
