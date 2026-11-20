# Threat model and limits

Leadline makes **no universal-protection claim**. A simulation shows how a hook treats this deposit, from this caller, at this block. Everything below is either mitigated or stated as a limit.

## Threats to depositors / curators
| # | Threat | Mitigation | Residual limit |
|---|---|---|---|
| T1 | Hidden exit fee (return delta) | Simulated haircut → BLOCK_FEE | — |
| T2 | Withdrawal lock (revert on remove), incl. burn-only locks | Simulated remove revert on both DECREASE and BURN exits (task 23) → BLOCK_LOCK | Conditional locks may not trigger in a fresh round trip |
| T3 | Hook behaves honestly under simulation (sender / locker / owner checks) | PositionManager path (same sender); **vault rehearses as itself** so rehearsal and real move share sender and msgSender (task 24) | Third parties reading public verdicts can still be fooled by H2-type hooks (stated). Task 10 only if task 24 fails |
| T4 | Upgradeable hook changes rules later (105 in registry) | Inspector bytecode scan (EIP-1967/beacon slot constants, EIP-1167, DELEGATECALL opcode) → BLOCK by default; vault re-rehearses before every move | codehash can't see proxy upgrades (H5). Non-standard proxies may escape the scan; upgrade *after* a deposit is not detectable |
| T5 | Time/block-triggered behaviour | Verdict freshness (maxAge); re-sim at gate time | Trigger after deposit is not detectable |
| T6 | hookData-dependent behaviour | Forward caller hookData; report differences | Can't enumerate all hookData |
| T7 | Gas griefing / returndata bomb in callbacks | Gas caps, bounded returndata copy, try/catch | Reported as BLOCK, not crash |
| T8 | Reentrancy into vault/simulator/registry | Reentrancy guards, checks-effects-interactions | — |
| T9 | Stale verdict / front-run between verdict and deposit (rsETH pattern) | Mandatory re-rehearsal in the same transaction as the move; registry maxAge for public readers | — |
| T10 | Share price manipulation on deposit/withdraw | Pro-rata liquidity units in kind, no price read (V-07); fees swept before share changes; rounding favours holders | Tested: deposit/withdraw at a manipulated price both lose for the attacker; same exposure as any plain LP |
| T11 | Malicious curator | On-chain bounds (per-pool cap, move rate, slippage, no self-withdraw), gate can't be bypassed, owner can replace curator | Curator can still pick poor-but-safe pools |
| T12 | Hook moves price in its callback | Detect price change between add and remove; flag | — |
| T13 | Simulator leaves state | Revert-based design; invariant test | — |
| T14 | Price moves | Out of scope: Leadline reports how the hook treats your money, not where the market goes | Stated |

## Hostile hook results (filled in by task 2)
| Variant | Result | Notes |
|---|---|---|
| H1 SenderAware | **Caught on PositionManager path; evades direct path** | PM path: BLOCK_FEE, haircut 500 bps. Direct path (sender = simulator): PASS. This is why PositionManager is the primary path. Test `test_H1_senderAware`. |
| H2 LockerAware | **NOT caught** (PASS on both paths) | On the PM path `IMsgSender(sender).msgSender()` = the simulator contract, so a hook that whitelists the simulator is honest to it. A real user through the same PM path is charged 5% (asserted). External rehearsals can't see this. Design argument (UNTESTED): if the vault runs the rehearsal as itself at gate time, `msgSender()` = the vault = the real mover, so a hook can't single out the rehearsal; it can only be hostile to the vault in both. Task 10 only matters for third parties vetting moves made from a different actor. Test `test_H2_*`. |
| H3 HookDataAware | **Partly caught** | `EMPTY_IS_HOSTILE`: caught with empty hookData, honest when hookData supplied; running both reveals the dependence (`verdict` differs). `PATTERN_IS_HOSTILE` (secret hash): PASS for empty and guessed hookData; caught only if the caller already holds the pattern. Cannot enumerate hookData. Tests `test_H3_*`. |
| H4 TimeBomb | **NOT caught before the trigger; caught by a fresh simulation after** | PASS at block N-, BLOCK_FEE after `vm.roll(bombBlock)`. A stored PASS goes stale silently, so freshness (maxAge) and gate-time re-simulation are required, not optional. Test `test_H4_timeBomb`. |
| H5 Upgradeable | **NOT caught by simulation or by codehash; caught by a fresh simulation after the swap** | PASS with honest impl, BLOCK_FEE after `upgradeTo(evil)`. `extcodehash` of the hook is the PROXY's and is identical before/after (asserted), so ARCHITECTURE §6's "codehash + impl re-check" does not detect it. The EIP-1967 impl slot can only be read off-chain (`vm.load`); no on-chain opcode reads another contract's storage. Detectable on-chain: the proxy bytecode embeds the EIP-1967 slot constant (asserted via code scan). Feeds V-09 / task 5. Test `test_H5_upgradeable`. |
| H6 GasGriefer | **Contained: reported as BLOCK_FAILED, simulator not bricked** | (a) infinite loop in beforeRemove, (b) infinite loop in beforeAdd: BLOCK_FAILED, `outOfGas`; whole rehearsal ~3.14M gas (cap 3M per phase). (c) 200 KB returndata bomb: BLOCK_FAILED, `returndataTruncated`; ~0.61M gas. Returndata copy bounded to 2048 bytes. Caller supplying too little gas gets a loud `InsufficientGas` revert, not a false BLOCK. Tests `test_H6_*`. |
| H7 Reentrant | **Blocked** | Hook re-entering `simulate` hits the guard (`Reentrancy`); calling `unlockCallback` -> `OnlyPoolManager`; calling `PositionManager.modifyLiquiditiesWithoutUnlock` -> `ContractLocked`. All selectors read back from the report. With a hook that swallows the failure the report is still the honest measurement and no state persists. Note: in swallow mode we can't observe whether the inner call executed (state rolls back); proof is the bubble-mode selectors. Tests `test_H7_*`. |

### Limits found in Section A (not previously stated)
- **BURN_POSITION exits** (closed in Phase 1, task 23): the simulator now rehearses both `DECREASE_LIQUIDITY` and `BURN_POSITION` (`rehearseBoth`). A burn-only lock hook (`BurnOnlyLockHook`) PASSes the decrease rehearsal and is BLOCK_LOCK on the burn rehearsal; a real burn reverts and a real decrease works (tested). Residual: a hook that distinguishes other exit shapes (e.g. partial decrease, decrease + later burn, a different `owner` than the rehearsal) isn't covered. The vault must exit only through a rehearsed-and-passed path.
- **Inspector limits** (Phase 2, V-09): the bytecode scan proves the presence of DELEGATECALL/CALLCODE/proxy patterns, not their absence of risk. A hook with no delegatecall can still be mutable through a configurable external CALL target or admin-set storage behind non-standard functions; admin detection (`owner()`, IAccessControl) is heuristic and can be hidden. Those hooks get T1/T2, not T3; the in-transaction re-rehearsal (task 7) remains the defence for what changes later.
- **Registry limits** (Phase 3): (1) the canonical rehearsal is full-range, empty hookData, 1e18 liquidity: a hook that keys on amount, tick range or hookData can pass it (H3). Custom-parameter records exist (`verdictOf`) but are separate records, never the canonical one. (2) A PASS stays served until `maxAge` blocks pass, so a time bomb (H4) can flip inside that window; the registry is a public signal, the vault re-rehearses. (3) Anyone can record, so a record can be made at a moment a hook behaves (H4) — it only ever states what the hook did to the simulator at that block (H2). (4) Pools whose full-range amounts at the canonical liquidity exceed int128 (extreme prices) fail the add and read BLOCK_ADD: the safe side. (5) Self-Multicall hooks read BLOCK_RISK (inspector false positive).
- **Vault limits** (Phase 4): (1) **Rehearsal can't make time pass.** Add and remove happen in one transaction; a hook that charges only positions older than N blocks evades the gate (time-bomb class, H4); conversely an anti-JIT hook that charges fast removals is (correctly) blocked. (2) **All-or-nothing withdrawals.** If a target hook blocks exits after admission (time-triggered lock), `withdraw` and `exit` revert until it unblocks; depositors' other positions are stuck with it. (3) If a target blocks adds after admission, `deposit` reverts. (4) Exposure caps use book (entry) values, not current value: approximate by design (no spot). (5) The vault itself has an owner (can replace the curator) and a curator who picks poor-but-safe pools (T11).
- **No pre-funded balance.** Rehearsal never settles tokens (add/remove net in one unlock, then revert), so hooks that pull tokens from `sender` via `transferFrom` aren't exercised as in a real deposit.
- **Hooks can't be gas-capped individually** (v4 forwards all gas). We cap per phase at the PositionManager/PoolManager call; a hook that uses >=90% of the cap is classed as gas exhaustion.
- **Rehearsal tells you what happens now, to this actor.** H2/H4/H5 are the shape of what it can't see.

## Invariants (task 11)
- The vault can't add liquidity to a target pool without a valid PASS for that pool.
- Simulation never changes persistent state.
- Share accounting: total shares × price per share = vault assets (within rounding); no depositor can withdraw more than their pro-rata share.
- The curator can never move funds to an address outside the vault's positions.
