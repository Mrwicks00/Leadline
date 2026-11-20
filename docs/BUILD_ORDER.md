# Build order — from Section B to submission

Work through the phases in order. One phase at a time. After each phase:
1. All tests green (`forge test`, plus fork tests for anything touching v4).
2. Update `TASKS.md` statuses, append to `docs/HISTORY.md`, log choices in `docs/DECISIONS.md`, new limits in `docs/THREAT_MODEL.md`.
3. `git commit` with a clear message.
4. Go straight to the next phase. Don't wait for the owner unless the phase lists a **STOP**.

Make design choices yourself using the best available evidence (source code, fork tests), log them with reasons in DECISIONS.md, and keep going. Stop only at the listed STOP points, or if a result contradicts a decision already in DECISIONS.md.

If the session ends mid-way, the next session resumes from the first phase whose tasks aren't `done`.

---

## Phase 0 — Housekeeping (tasks 25, 26)
- `git init`, sensible `.gitignore` (`.env`, `out/`, `cache/`, `broadcast/`, `node_modules/`). Keep `lib/` as pinned clones or convert to submodules at the pinned commits; pick one and log it.
- README was restored by the owner; check it's correct, commit.
- If `.env` has no private RPC key (task 27), carry on with the public RPC and note fuzz-run limits in HISTORY.

## Phase 1 — Exit simulator (tasks 4, 23)
- Promote `test/proof/ExitSimulatorProto.sol` to `src/simulator/ExitSimulator.sol` + `src/types/ExitReport.sol`. Clean API: `rehearse(PoolKey, liquidity params, hookData, exitPath) returns (ExitReport)` and a `classify(report) → Verdict` with bps threshold as a parameter.
- Task 23: rehearse BURN_POSITION exits as well as DECREASE_LIQUIDITY. Report both. Prove with a hook that only misbehaves on burn exits.
- Keep all Section A proof tests passing against the promoted contract.
- Done when: unit + fork tests green, including a burn-only lock hook → BLOCK_LOCK on the burn path.

## Phase 2 — Hook inspector (task 5, V-09)
- Permission flags from the address bits.
- Bytecode scan via `extcodecopy`: opcode walk that skips PUSH data; detect DELEGATECALL (0xf4), EIP-1967 impl/admin/beacon slot constants, EIP-1167 prefix. Any hit → T3.
- Admin powers: best-effort `owner()` / AccessControl probes with bounded gas; labelled heuristic.
- Tiers per ARCHITECTURE §5.
- Done when: H5 proxy → T3/BLOCK; Normal/ExitFee/ExitLock tiered correctly; gas of a scan on a large hook measured and bounded.

## Phase 3 — Verdict registry (task 6)
- `record(PoolKey, params)` permissionless: rehearse + inspect + store. `latest(PoolId)`. maxAge freshness → UNVERIFIED. Events for indexers/frontend.
- Done when: unit + fork tests, including stale → UNVERIFIED and H4 time bomb flipping after re-record.

## Phase 4 — Curator vault hook (task 7, V-03, V-07)
- First answer **V-07** (share pricing without spot) and **V-03** (gas of in-transaction re-rehearsal). Pick the method that defeats spot-manipulation drains (Arrakis V1 class), prove it with a manipulation test, log the choice.
- BaseHook + `getHookPermissions`; mined address. Depositors get shares; hook owns liquidity; external LPs can't add to the vault's own pool.
- Curator role with on-chain bounds: per-target-pool cap (% of TVL), move rate limit, slippage cap, no transfers to non-vault addresses, owner can replace curator. Emergency exit to idle always allowed.
- `rebalance`: mandatory in-transaction re-rehearsal **as the vault** (exact pool, amounts, hookData, exit path) → inspector tier check → real move only on PASS, else revert `ExitUnsafe(verdict)`.
- Vault exits target positions only through the rehearsed exit path.
- Done when: unit + fork tests; gate can't be bypassed; pricing manipulation test fails to extract value.

## Phase 5 — Revert adapter (task 8)
- Own `src/interfaces/IPositionFeeQuoter.sol` (signature from CONTEXT.md; don't copy BUSL code). Adapter reads the registry: PASS → fee part of the stored report; any BLOCK/UNVERIFIED → revert with a clear error. Document that a revert breaks valuation of already-admitted positions.
- Done when: tests for PASS / BLOCK_FEE / stale.

## Phase 6 — Tests (tasks 11, 12, 24)
- Unit, fuzz, invariant: gate unbypassable, simulator leaves no state, share accounting holds, curator can't move funds outside vault positions.
- Adversarial: H1–H7 against the vault (not just the simulator), reentrancy, gas griefing, hookData-dependent hooks.
- **Task 24:** H2 LockerAware against the vault's own re-rehearsal. Pass = the hook can't charge the vault's real move while staying honest to its rehearsal.
- If task 24 **fails**: set task 10 to `todo` and do it now (off-chain fork checker that impersonates the real actor), then continue.
- Done when: all green; invariant runs as high as the RPC allows.

## Phase 7 — Real hooks (task 13, V-10)
- Pick real hooks from github.com/Uniswap/hooklist with remove flags (include some of the 27 with `afterRemoveLiquidityReturnsDelta`) on pools with liquidity, on whichever chain has them (Unichain / Ethereum / Base). Run rehearsal + inspector on a fork. Record chain, pool id, hook, report and verdict in `docs/REAL_HOOKS.md`.
- Done when: at least 5 real hooks reported, including at least one that passes despite having removal flags.

## Phase 8 — Curator bot (task 9)
- TypeScript + viem in `bot/`. Watches configured target pools, calls registry `record`, then `vault.rebalance`. Logs each verdict clearly for the demo. Works against anvil fork and Unichain Sepolia.

## Phase 9 — Deploy (task 14)
- Scripts: mine hook addresses, deploy simulator, inspector, registry, vault hook, adapter, demo hooks (Normal, ExitFee, ExitLock, one hostile), init demo pools with liquidity.
- **STOP** if `.env` has no funded deployer key (task 28): finish the scripts, run them on an anvil fork end-to-end, then stop and tell the owner exactly what to add.
- Verify contracts on the explorer. Record addresses + tx hashes in `deployments/unichain-sepolia.json` and README.

## Phase 10 — Frontend, demo, README (tasks 15, 16, 18)
- `app/`: minimal frontend. Paste a pool → exit report (amount back, hook cut, revert, tier, verdict). Vault view: TVL, positions, last rebalance and its verdict.
- `docs/DEMO.md`: final click-by-click demo script, following the order already there (pass → block fee → block lock → real hooks → hostile limit → Revert adapter).
- README for judges: architecture diagram, how the rehearsal works, threat model + hostile table, limitations stated plainly, integration guide (curators, vaults, Revert), deployed addresses, how to run tests, evidence links.

## Phase 11 — Submission prep (tasks 17, 19)
- `docs/submission/video-talking-points.md`: short bullet points for the owner to speak in his own words (not a script to read). Include a shot list matching the demo.
- `docs/submission/progress-update-1.md`, `progress-update-2.md`, `final-submission.md`: ready-to-paste text using Project ID HK-UHI11-1301, written plainly, with real numbers from tests and deployments.
- **STOP:** report that everything is ready and what the owner must do himself (record the video, submit the forms).
