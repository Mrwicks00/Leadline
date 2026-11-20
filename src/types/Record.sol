// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Verdict} from "./ExitReport.sol";
import {Tier} from "./Inspection.sol";

/// @notice What consumers see. UNVERIFIED (0) is the default and also what a stale record reads as.
enum RegistryVerdict {
    UNVERIFIED, // never recorded, or older than maxAge
    PASS,
    BLOCK_FEE, // an exit path pays out less than the deposit cost
    BLOCK_LOCK, // an exit path reverts
    BLOCK_ADD, // the deposit reverts
    BLOCK_RISK, // rehearsal passed but the inspector's tier does not admit it (T3, or T2 over the cap)
    BLOCK_FAILED // gas exhaustion / returndata bomb
}

/// @notice Compact stored record (3 slots). The full ExitReports are published in an event.
struct StoredVerdict {
    RegistryVerdict verdict; // the verdict at record time (freshness is applied on read)
    Tier tier;
    Verdict decreaseVerdict; // per-exit rehearsal verdicts
    Verdict burnVerdict;
    uint16 haircutBps; // worst of the two exit paths, capped at 10_000
    uint64 blockNumber; // 0 = never recorded
    uint64 timestamp;
    bool upgradeable; // inspector bytecode-scan signal
    address hook;
    bytes32 hookCodeHash; // codehash at record time (informational: it cannot reveal a proxy upgrade)
}
