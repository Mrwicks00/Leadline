// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @notice Risk tier (ARCHITECTURE §5).
enum Tier {
    T0, // no liquidity callbacks: the hook can't touch adds/removes
    T1, // liquidity callbacks, no return-delta, no admin signal, no upgrade signal
    T2, // return-delta flags or admin powers, no upgrade signal: PASS only if haircut <= cap
    T3 // upgrade signal (bytecode scan hit) or unknown code: BLOCK by default
}

/// @notice What HookInspector found. Bytecode signals are exact facts about the code; admin signals are
/// heuristics (a hostile hook can fake or hide them).
struct Inspection {
    address hook;
    uint16 flags; // low 14 bits of the hook address (v4 permissions)
    bool liquidityCallbacks; // any of before/after add/remove
    bool returnDelta; // afterAddLiquidityReturnDelta or afterRemoveLiquidityReturnDelta
    // ---- bytecode scan (exact)
    uint256 codeSize;
    bytes32 codeHash;
    bool noCode; // non-zero hook address with no code
    bool codeTooLarge; // larger than the scan limit: not scanned, treated as unknown
    bool delegatecallOp; // DELEGATECALL (0xf4) reachable as an opcode
    bool callcodeOp; // CALLCODE (0xf2) reachable as an opcode
    bool eip1967Slot; // PUSH32 of the EIP-1967 implementation or admin slot (or the legacy zeppelinos slot)
    bool eip1967Beacon; // PUSH32 of the EIP-1967 beacon slot
    bool eip1167Clone; // runtime starts with the EIP-1167 minimal-proxy prefix
    bool eip7702Delegated; // runtime is an EIP-7702 delegation designator (0xef0100 || address)
    // ---- admin probes (heuristic)
    bool hasOwner; // owner() returned a non-zero address
    address owner;
    bool accessControl; // supportsInterface(IAccessControl) == true
    // ---- result
    bool upgradeable; // any bytecode upgrade signal, or unknown code
    Tier tier;
}
