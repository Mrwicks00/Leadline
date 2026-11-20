# Session history

Append one entry per session: date · tasks covered · what shipped · evidence (tests / txs) · what changed · next.

## Session 0 — 2026-11-17 / 2026-11-20 (planning, in Claude chat)
- Researched UHI11 opportunities; opp-05 survived red-teaming with source-code evidence (see CONTEXT.md).
- Named Leadline, registered (HK-UHI11-1301).
- Decided: curator vault hook with the exit gate built in; PositionManager-path simulation; proof first.
- Verified G22 (Revert IPositionFeeQuoter: view-only, fees-only, BUSL).
- Wrote README, TASKS, CLAUDE.md and docs/.
- **Next:** Session 1 — scaffold, VERIFY V-01/02/04/05, then Section A proof.

## Session 1 — 2026-11-20 (scaffold, verification, Section A proof)
- Tasks: 20, 21 done; 1, 2, 3 done. Section A gate passed.
- Shipped: Foundry scaffold + pinned deps; `deployments/unichain-sepolia.json`; VERIFY V-01/02/04/05 answered with file+line evidence; NormalHook/ExitFeeHook/ExitLockHook; hostile H1-H7; `ExitSimulatorProto` (PositionManager primary, direct secondary); `test/proof/ProofFork.t.sol`.
- Evidence: `forge test --match-path "test/proof/*"` on a Unichain Sepolia fork: 28 passed, 0 failed. ExitFee 5% measured as exactly 500 bps; Normal haircut 1 wei; ExitLock selector captured; no state left behind asserted on every rehearsal; native-ETH pool covered; real round trip matches rehearsal within 1 wei.
- Learned: no nested-unlock problem (use `modifyLiquiditiesWithoutUnlock`); hostile results in THREAT_MODEL (H2, H4, H5 evade; H1 caught only via PositionManager; H6/H7 contained). Codehash does not reveal proxy upgrades.
- Next: owner decision on H5 detection design and task 10; then Section B (task 4 promotes the prototype).

## Owner review — 2026-11-20 (Claude chat)
- Accepted Section A. Decisions on H5, H2/task 10, burn exits logged in DECISIONS.md. Tasks 23–28 added. ARCHITECTURE §4–§7 updated. BUILD_ORDER.md added. README restored.
- **Next:** BUILD_ORDER Phase 0 onward.

## Session 1b — 2026-11-20 (Phase 0: housekeeping)
- Tasks 25, 26 done. `git init -b main`; `lib/` converted to 7 submodules at pinned commits; `.gitignore` already covers `.env out/ cache/ broadcast/ node_modules/`. README checked: accurate, kept as is.
- Tests: `forge test` 28 passed, 0 failed (on new forge-std v1.17.0).
- No private RPC key yet (task 27): public RPC still in use; fuzz limited to 8 runs.
- No new limits for THREAT_MODEL.
- Next: Phase 1 (tasks 4, 23) when the owner says go.

## Session 1c — 2026-11-20 (Phase 1: exit simulator, tasks 4 + 23)
- Shipped: `src/types/ExitReport.sol`, `src/simulator/ExitSimulator.sol` (promoted from the prototype; clean API, `classify` with a tolerance parameter, strict report decoding, constructor zero checks); `BurnOnlyLockHook`; burn-exit tests; unit tests for classify.
- Tests: `forge test` = 42 passed, 0 failed (37 fork on Unichain Sepolia: 28 Section A unchanged + 9 burn/classify; 5 unit incl. 2 fuzz at 256 runs). Fuzz on fork stays at 8 runs (public RPC).
- Task 23 result: burn-only lock hook → decrease rehearsal PASS, burn rehearsal BLOCK_LOCK with `BurnLocked` selector; real burn reverts, real decrease works. ExitFee burn matches a real burn within 1 wei; burn exit works on native-ETH pools and under gas griefing.
- Learned: prototype had a latent bug in decoding the report (see DECISIONS).
- Next: Phase 2 (hook inspector, task 5) when the owner says go.

## Session 1d — 2026-11-20 (Phase 2: hook inspector, task 5, V-09)
- Shipped: `src/types/Inspection.sol`, `src/inspector/HookInspector.sol` (flags, opcode-walk bytecode scan, EIP-1967/1167/7702 detection, heuristic admin probes, tiers, `admits` gate rule, codehash cache); mocks `OwnedPausableHook`, `AccessControlledHook`, `ProbeGriefer`; 31 unit tests + 1 fork test.
- Tests: `forge test` = 74 passed, 0 failed (37 Section A/Phase 1 fork, 1 inspector fork, 31 inspector unit, 5 classify unit).
- Results: H5 proxy → T3 (DELEGATECALL + EIP-1967 slot), `admits` false at zero haircut; Normal/ExitLock/BurnOnlyLock → T1; ExitFee → T2; owned/AccessControl hooks → T2; renounced owner → T1; clone/7702/CALLCODE/beacon → T3.
- Gas: real PoolManager 1.40M / PositionManager 1.52M first scan, ~9k cached; synthetic worst 1.97M. First implementation cost 4.5M — a mask bug sent most bytes to the slow path; fixed and covered by differential fuzz.
- Learned: on-chain inspection can't see storage; real PositionManager is flagged (self-Multicall delegatecall) — accepted false positive. PoolManager reports an owner (protocol-fee owner).
- Next: Phase 3 (verdict registry, task 6) when the owner says go.
