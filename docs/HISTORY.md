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

## Session 1e — 2026-11-20 (Phase 3: verdict registry, task 6)
- Shipped: `src/types/Record.sol`, `src/registry/VerdictRegistry.sol`; `test/fork/ForkBase.sol`, `test/fork/VerdictRegistryFork.t.sol` (18 fork tests), `test/unit/VerdictRegistryCombine.t.sol` (8 unit incl. 1 fuzz).
- Tests: `forge test` = 100 passed, 0 failed. A mutation check (forcing every verdict to PASS) made 10 registry tests fail, so the tests do pin the verdict logic.
- Results: Normal → PASS/T1; no-hook pool → PASS/T0; ExitFee → BLOCK_FEE/T2 (~500 bps); ExitLock and burn-only lock → BLOCK_LOCK (burn-only shows decrease PASS, burn BLOCK_LOCK); honest H5 proxy → BLOCK_RISK/T3, then BLOCK_FEE after upgrade + re-record; uninitialised pool → BLOCK_ADD; native-ETH pools; tick spacings 1/10/60/200; stale → UNVERIFIED (fresh at exactly maxAge); H4 time bomb flips after re-record (old PASS still served inside maxAge — the stated limit); poisoning attempt via custom hookData does not touch the canonical verdict; H6 → BLOCK_FAILED and registry still works; H7 re-entry into the registry is blocked; under-supplied gas reverts loudly.
- Gas: first record ≈ 1.23M (incl. one-time scan), griefer ≈ 6.9M.
- Not changed: Phase 2 scanner kept as is (owner didn't ask to simplify).
- Next: Phase 4 (curator vault hook, task 7, V-07, V-03) when the owner says go. Note Phase 4 is the largest phase; first answer V-07 and V-03 and expect a design STOP-worthy choice for share pricing.

## Session 1f — 2026-11-20 (Phase 4: curator vault hook, task 7, V-03, V-07)
- Shipped: `src/simulator/ExitRehearsal.sol` (shared engine; ExitSimulator now thin), `src/vault/LeadlineVaultHook.sol`, `src/vault/LeadlineShares.sol`; `test/fork/LeadlineVault.t.sol` (25 fork tests incl. 1 fuzz). Foundry via_ir restriction for the vault.
- Tests: `forge test` = 125 passed, 0 failed. Mutation checks: forcing the gate's verdict to PASS fails 5 vault tests; rounding the idle charge down fails the dilution fuzz.
- Gate results (all real moves on the fork): home pool and Normal admitted (book = actual cost; rehearsal state rolled back); ExitFee → `ExitUnsafe(BLOCK_FEE)`; ExitLock → `ExitUnsafe(BLOCK_LOCK)`; honest H5 proxy → `TierNotAdmitted(T3)` though its rehearsal passes; gas griefer → `ExitUnsafe(BLOCK_FAILED)`; uninitialised → `BLOCK_ADD`; H4 time bomb admitted before, blocked on the next entry after the trigger; burn-only lock admitted and exits cleanly (DECREASE then empty BURN). Access, pair, cap, rate limit, max positions, curator replacement, owner emergency exit all tested.
- Pricing (V-07): manipulation before deposit → attacker −0.105e18; before withdraw → attacker 199.88 vs 200.00 fair; no dilution (fuzz); fees and donations don't gift newcomers; native-ETH vault end to end.
- V-03: `enter` ≈ 3.13M gas; deposit ≈ 208k, withdraw ≈ 154k (2 positions).
- Learned: single contract was 31 KB → share token split out + via_ir for the vault only. In-tx rehearsal can't emulate time between add and remove (new limit). Fixed during the phase: deposit into an emptied position, zero-payment mint, two test bugs (prank consumed by an argument call, under-funded native deposit).
- Next: Phase 5 (Revert adapter, task 8) when the owner says go.

## Session 1g — 2026-11-20 (Phase 5: Revert adapter, task 8)
- Shipped: `src/interfaces/IPositionFeeQuoter.sol` (own file), `src/adapters/RevertFeeQuoterAdapter.sol`; `test/unit/RevertFeeQuoterAdapter.t.sol` (3 incl. 1 fuzz), `test/fork/RevertFeeQuoterAdapterFork.t.sol` (14 fork tests incl. 1 fuzz, real minted positions).
- Tests: `forge test` = 142 passed, 0 failed (warm run 75 s). Mutation checks: removing the fail-closed revert fails 4 tests; rounding the quote down fails 4 (unit + fork + fuzz).
- Results: Normal/no-hook/native pools → PASS, quote 0; 1 bp exit-fee hook (PASS inside the 2 bp tolerance) → quote = ceil(gross/10_000); 500 bp fee → `Blocked(BLOCK_FEE)`; lock → `Blocked(BLOCK_LOCK)`; honest proxy → `Blocked(BLOCK_RISK)`; never recorded → `Unverified`; stale → `Unverified` (fresh at exactly maxAge), re-record restores it; H4 flips to `Blocked` after re-record (old PASS served inside the window = stated limit); unknown/zero tokenId → `UnknownPosition`; two positions in one pool quote the same.
- Infrastructure: the first full run hit HTTP 429 from the public RPC (4 fork suites in parallel, ~100 tests, all unpinned). Fixed by pinning all fork tests to block 68,304,454 (see DECISIONS). Cold single-threaded 9 min; warm 75 s.
- Next: Phase 6 (tests: tasks 11, 12, 24) when the owner says go. Note: that phase includes task 24 (H2 against the vault's own re-rehearsal), which may trigger the task 10 fallback.

## Session 1h — 2026-11-25 (Limit fixes, task 29 = limit 1)
- Shipped: probe mode in the rehearsal engine (`_probe`, `ExitMath`), vault `probe`/quarantine/fresh-probe rule/first tranche + probation/25% cap, inspector reachability rule, hostile hooks H8 (age-gated fee) and H9 (admin flips a fee), 8 new vault tests + inspector liveness tests + report-size guard.
- Tests: `forge test` = 152 passed, 0 failed (103 fork on the pinned block, 49 unit). Four mutation checks on the new vault logic (probe never quarantines; deposit skips the check; no tranche; probe ignores the verdict) each fail 1–3 tests.
- Results: an age-based hook passes entry, is caught by the probe once the position is old, and the vault stops taking new money; worst-case loss measured at 1.2% of the vault (10% fee × 11.6% first-tranche slice). An admin who flips a fee on is caught and the quarantine heals when it flips back. Probe costs ~122k gas per position.
- Problems found and fixed on the way: (1) the vault outgrew EIP-170 (see DECISIONS for the cuts); (2) the vault's own bytecode was flagged T3 by the inspector because of dead trailing data — fixed with the reachability rule, which also removes the same false positive for real hooks in Phase 7; (3) new limit recorded: `tx.origin`-aware hooks (task 40).
- Honest status of the 11 limits: L1 reduced (not closed: money already in is exposed until exited). L2–L11 not started.
- Next: task 30 (L2 stuck withdrawals) when the owner says go.

## Session 1i — 2026-11-25 (Limit 2, task 30: partial — STOPPED at a size decision)
- Built on branch `l2-claims-wip`: per-position isolated exits (own gas-capped self-call, no returndata copied), same-instant reference post-check (`Haircut`), earmarked claims (`claims`, `Position.earmarked`, `claim()`), `exit()` that respects earmarks, effective-liquidity share accounting, precise per-slice gas check. Test hook H10 (owner can lock exits). Vault tests split into `VaultBase` + 3 files (the single test contract's creation code had passed the 49,152-byte limit).
- Tests: 9 L2 tests pass (incl. 24-run fuzz on conservation and no dilution; gas burner and returndata bomb isolated; a 20% fee switched on is earmarked and refused on claim until it stops). They pass only with the inspector's scan limit raised in a local run: the vault is 26.9 KB, over the limit, so the real build fails `--sizes` and the inspector reads it as "too large, T3".
- Result: L2 logic is proven; deployability is not. See DECISIONS "STOP".
- Not done on this branch: full regression, docs for L2 in ARCHITECTURE/THREAT_MODEL (waiting on the size decision, since the engine split changes what the vault contains).
- Next: owner's yes/no on the engine split; then finish L2, run everything, merge.

## Session 1j — 2026-11-25 (Limit 2, task 30: finished, engine split)
- Owner said yes to the engine split. Done: `RehearsalEngine` (delegatecall target), vault routes rehearsal/probe/callback through it, home-pool tier check skipped for the vault's own hook, `claim` got `acceptHaircut`, per-slice gas check, engine/other-vault tests, second-leaver test.
- Tests: `forge test` = **164 passed, 0 failed** (115 fork on the pinned block, 49 unit). Vault 23,132 B (limit 24,576). Four mutation checks on the L2 logic all fail tests.
- Honest corrections to what I said earlier: the engine split freed 3.7 KB, not ~7 KB; and the first claim design could lock a permanently-charged slice forever (fixed with `acceptHaircut`).
- Status of the 11 limits: L1 reduced (done), L2 closed (done). L3–L11 and the new task 40 remain.
- Next: task 31 (L3, post-checks on deposits/exact shapes) when the owner says go.

## 2026-11-28 — L3 + L12 (tasks 31, 40)
Shipped: reference check on real deposit slices; reuse of the withdraw check (now one helper `_off`); H11_PartialAware mock; 4 new fork tests (LeadlineVaultPost). 168 tests pass; deposit-check mutation fails the test as expected. Next: task 32 (L4) on owner's go.

## 2026-11-28 — L4 (task 32)
Shipped: owner allowlist (`approvedPool`, `setPoolApproved`, `PoolNotApproved`), test helpers approve before entering, 1 new test. 169 tests. Next: task 33 (L5) on owner's go.

## 2026-11-28 — L5 + L10 (tasks 33, 38)
Shipped: `Rehearser` implementation + clone factory use in ExitSimulator, `_fund` hook in ExitRehearsal, H12 mock, 4 new fork tests (RehearserFork); H1/H2 proof tests updated. 173 tests pass; removing the borrow fails the funded-pull test. Vault unchanged (23,459 B). Next: task 34 (L6) on owner's go.

## 2026-11-28 — L6 (task 34)
Shipped: `canonicalShapes`, per-shape hashes, worst-wins `latest`, 2 new registry tests + one updated. 175 tests pass; limiting `_worst` to one shape fails the new test. Next: task 35 (L7) on owner's go.

## 2026-11-30 — L7 (task 35)
Shipped: `MAX_WINDOW`, adapter `maxAge` + constructor arg, new tests (window bounds, adapter tighter than registry), windows moved to 30 in tests. Also fixed a stray `uinti256` typo that had appeared in test/unit/VerdictRegistryCombine.t.sol (not in the last commit). 177 tests pass. Next: task 36 (L8) on owner's go.

## 2026-11-30 — L8 (task 36)
Shipped: `tryQuote` + 2 fork tests (statuses; blocked). Adapter fork suite 17/17, unit suite passes. Next: task 37 (L9) on owner's go.

## 2026-11-30 — L9 (task 37)
Shipped: measurement test (skipped unless REAL_HOOKS=1) + sample data + docs/REAL_HOOKS.md first section; vault `setDelegateOk`; H13 mock; 1 new fork test. 180 pass, 1 skipped (the measurement). Vault 23,871 B. Next: task 39 (L11) on owner's go; Phase 7 will extend REAL_HOOKS.md.

## 2026-11-30 — L11 (task 39)
Shipped: price-sized liquidity (`sizedLiquidity`, `canonicalParams(key)` now view + pure overload), unit fuzz + extreme-price tests, fork test on pools at ticks +/-880,000 and 276,000. 183 pass, 1 skipped (real-hook measurement). All 11 limits worked through (see TASKS). Next phases per BUILD_ORDER: 6 (tasks 11, 12, 24), 7 (real hooks), 8 (bot), 9 (deploy), 10 (frontend), 11 (submission) — each on owner's go.

## 2026-12-01 — Phase 6 (tasks 11, 12, 24)
Shipped: 3 adversarial/task-24 tests (LeadlineVaultAdversarial), 4 invariants (LeadlineVaultInvariant), H14_GasAware, and a vault fix (same-gas-cap real moves). 190 tests pass, 1 skipped. Vault 24,172 B (404 spare). Task 24 passed so task 10 stays deferred. Next: Phase 7 (real hooks) on owner's go.

## 2026-12-01 — Phase 7 (task 13)
Shipped: `test_rehearseRealHooks` (skipped unless REAL_HOOKS=1), REAL_HOOKS.md Phase 7 section (57 hooks). Normal suite unchanged (190 pass, 2 skipped measurement tests). Needs owner: archive/log RPC key (task 27) to rehearse real pools with liquidity. Next: Phase 8 (curator bot) on owner's go.

## 2026-12-01 — Phase 8 (task 9)
Shipped: bot/ (tick logic, viem chain layer, CLI with --once/--dry-run, config example, README), 11 tests. Contract suite untouched (190 pass). Live run deferred to Phase 9. Next: Phase 9 (deploy) on owner's go; needs a funded deployer key (task 28).

## 2026-12-01 — Phase 9 (task 14)
Shipped: script/Deploy.s.sol; live deployment (deployments/unichain-sepolia.json with tx hashes); bot run live (bot/LIVE_RUN_2026-12-01.log) and on a fork; bot fixes (read at record block, no re-entry, key without 0x, gas estimate + 30%). Blockscout verification was rate-limited ("Too many requests") during the script run; a slow retry is running; contracts are deployed and callable regardless. Bot tests 12 pass; contract tests unchanged (190). Next: Phase 10 (frontend, demo, README) on owner's go.

## 2026-12-01 — Phase 10 (tasks 15, 16, 18)
Shipped: app/ (Next.js, builds clean, desktop and mobile screenshots reviewed, four presets verified), docs/DEMO.md rewritten, README rewritten. Contract and bot tests unchanged. Next: Phase 11 (submission drafts) on owner's go; owner still needs to record the video and submit.

## 2026-12-01 — Slide deck (owner request)
deck/Leadline-deck.pptx: 10 slides, plain design, notes per slide (problem, idea, what we built, how the vault protects depositors, tests with screenshots of the real test run, hostile hooks, real hooks by name, live deployment with a site screenshot, limits and next). Built from deck/build2.js; screenshots in deck/shots (terminal output rendered from the real forge and vitest runs). A first, more decorated version was replaced at the owner's request. No PowerPoint or LibreOffice on this machine: validated the file structure, not the rendering.

## 2026-12-04 - explorer verification finished
All 12 deployed contracts are verified on Blockscout (and on Sourcify). Why the earlier attempts failed: forge compiles every file the vault imports (ExitMath, HookInspector, the simulator, the registry, the adapter, the demo hooks) with the `vault` profile (via-IR, optimizer runs 1), and verification must name that profile (`--compilation-profile vault`); the default profile never matched. Sourcify gave an immediate match / no-match answer per profile, which found it. The explorer's rate limit is why it was slow.
