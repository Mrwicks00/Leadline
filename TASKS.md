# Leadline — Tasks

Project ID: HK-UHI11-1301 · Status key: `todo` · `doing` · `done` · `blocked`

Rule: nothing gets built that isn't on this list. New work gets added here first.
Open technical questions that block a task live in `docs/VERIFY.md` (V-01…V-10); answer them before coding that task.
Order of work: `docs/BUILD_ORDER.md`.

## A. Proof (gate: must pass before B–F)
| # | Task | Status | Notes |
|---|---|---|---|
| 1 | Test hooks: Normal, ExitFee, ExitLock | done | ExitFee via afterRemoveLiquidityReturnDelta; ExitLock reverts in beforeRemoveLiquidity |
| 2 | Hostile hook that behaves differently under simulation | done | Checks sender / owner / hookData; defines coverage limit |
| 3 | Simulator prototype on fork via real PositionManager path | done | 28/28 fork tests, see HISTORY S1. Pass: Normal → PASS, ExitFee → BLOCK, ExitLock → BLOCK; full criteria in docs/PROOF_PLAN.md |

## B. Core contracts
| # | Task | Status | Notes |
|---|---|---|---|
| 4 | Exit simulator (unlock → add/remove → measure BalanceDelta → revert with report) | done | Promoted to `src/simulator/ExitSimulator.sol` + `src/types/ExitReport.sol` (Phase 1). Promote `test/proof/ExitSimulatorProto.sol` to `src/` |
| 23 | Burn-exit rehearsal: rehearse both DECREASE_LIQUIDITY and BURN_POSITION exits; report both | done | Added 2026-11-20. Burn path burns NFT before modifyLiquidity (PositionManager.sol:431 vs :444) |
| 5 | Hook inspector (flags, upgradeable/proxy, admin powers, risk tier) | done | Upgrade detection = on-chain bytecode scan → BLOCK by default (DECISIONS 2026-11-20). V-09 |
| 6 | Verdict registry (latest report per pool + block) | done | maxAge freshness; stored verdicts are a public signal, not the vault's only defence |
| 7 | Curator vault hook (shares, hook-owned liquidity, bounded curator, Leadline-gated moves, fair share pricing) | done | No spot pricing (V-07). **Re-rehearse as itself right before every move (mandatory)** (V-03). Exit only via the rehearsed exit path |
| 8 | Revert adapter (IPositionFeeQuoter, fees only) | done | Own interface file; Revert is BUSL |

## C. Off-chain
| # | Task | Status | Notes |
|---|---|---|---|
| 9 | Curator bot for demo | done | bot/ (TypeScript + viem): records verdicts, enters only what registry + owner allowlist + the vault's own eth_call admit, probes aged positions, exits quarantined. 11 unit tests pass (mock chain; viem encoding checked against cast). Live run on an anvil fork / Unichain Sepolia needs the deployed contracts: part of task 14's done-when. Done 2026-12-01. |
| 10 | Owner-context fork checker | deferred | Build only if task 24 fails (DECISIONS 2026-11-20) |

## D. Testing
| # | Task | Status | Notes |
|---|---|---|---|
| 11 | Unit, fuzz, invariant tests | done | Gate unbypassable; simulator leaves no state; share accounting holds |
| 12 | Adversarial tests | done | Hostile hooks, reentrancy, gas griefing, hookData-dependent hooks |
| 24 | Test: vault rehearsing as itself defeats H2 (LockerAware) | done | Added 2026-11-20. Pass = hook can't charge the vault's real move while staying honest to its rehearsal. Fail → task 10 becomes todo |
| 13 | Fork tests against real hooks from Uniswap/hooklist | done | 57 real Ethereum hooks rehearsed on a fork (18 PASS incl. 7 with removal flags, 3 with return-delta; 6 BLOCK_ADD; 33 INIT_FAILED). Fresh pools, not real pools with liquidity (needs archive RPC). Results in docs/REAL_HOOKS.md. Done 2026-12-01. |

## E. Deployment
| # | Task | Status | Notes |
|---|---|---|---|
| 14 | Unichain Sepolia deploy (mine hook address, verify, record proof) | done | Deployed 2026-12-01 (vault 0x624De81C19e4b2C2E46945424FEf8A4c6e45aA00, registry 0xE8c17a51A79C10B4E91B69d8958A8441a72AD6F4); addresses + tx hashes in deployments/unichain-sepolia.json; bot ran live (bot/LIVE_RUN_2026-12-01.log). Source verification on the explorer: see HISTORY (the explorer rate-limits). |

## F. Demo & submission
| # | Task | Status | Notes |
|---|---|---|---|
| 15 | Minimal frontend (pool → exit report; vault view) | done | app/ (Next.js 15, viem, self-hosted fonts): live sounding of any hook against the deployment (read-only call), four demo pools, vault book from the chain. Builds clean; screenshots checked desktop + mobile. Done 2026-12-01. |
| 16 | Demo script (pass / block fee / block lock / hostile hook as limit) | done | docs/DEMO.md: eight steps against the live deployment, including the admin-switch flip and the bot's probe + quarantine + exit. Done 2026-12-01. |
| 17 | Video — own voice, clean audio | todo | **Owner records.** Claude Code prepares talking points (not a word-for-word script) in docs/submission/ |
| 18 | README: architecture, threat model, limitations, integration | done | README.md rewritten for judges (what, how, tested, limits, integrate, deployed addresses, run). Done 2026-12-01. |
| 19 | Atrium progress updates (2) + final submission | todo | **Owner submits.** Claude Code drafts the text in docs/submission/. Use HK-UHI11-1301 |

## H. Housekeeping (added 2026-11-20)
| # | Task | Status | Notes |
|---|---|---|---|
| 25 | git init + first commit; commit after every phase | done | Phase 0, 2026-11-20. `lib/` = submodules at pinned commits |
| 26 | Restore project README (forge init overwrote it) | done | Checked: content correct (status, docs list, commands). Committed unchanged |
| 27 | RPC key in `.env` for more fuzz runs | todo | **Owner action.** Public RPC limited fuzz to 8 runs |
| 28 | Funded deployer key in `.env` for Unichain Sepolia | todo | **Owner action.** Needed for task 14 |

## I. Limit fixes (added 2026-11-25, owner OK: fix all 11 limits from the Phase 5 list, in order)
Label = honest outcome: CLOSE (fully fixable), REDUCE (bounded, not zero), SAFE-SIDE (only blocks good hooks).
| # | Limit | Status | Plan |
|---|---|---|---|
| 29 | L1 Hook turns bad after entry (age-based charges, admin flips) — REDUCE | done | Probe the real, aged position (rehearse its exit as the vault, then revert); quarantine on fail; new money only enters when every position has a fresh probe; first-tranche cap + probation; per-pool cap 25% |
| 40 | L12 (new) Hook recognises the caller by `tx.origin` (known curator/keeper) and is honest only to them — REDUCE | done | Found while building L1. Entry rehearsals and probes are sent by known addresses; depositors' withdrawals come from others. Plan: L2+L3 post-checks turn a silent fee into a blocked/earmarked slice; test an OriginAware hook (task 24 companion); consider making the vault call itself from varying origins is impossible, so stay with detection at withdraw time |
| 30 | L2 One stuck position blocks every withdrawal — CLOSE | done | Per-position isolated exits; blocked slices become claims (earmarked liquidity) redeemable later. Done 2026-11-25 (with the engine split that made it fit). |
| 31 | L3 Partial deposit/withdraw amounts never rehearsed — CLOSE | done | Every real INCREASE/DECREASE slice is checked against the same-instant reference at its own size (deposit must not cost more, withdraw must not pay less, within tolerance), else Haircut. Done 2026-11-28. |
| 32 | L4 Curator picks poor-but-safe pools — REDUCE | done | Owner-only `setPoolApproved` allowlist; `enter` reverts `PoolNotApproved` otherwise (home pool exempt). Curator still chooses amounts/timing and cannot approve its own pick. Done 2026-11-28. |
| 33 | L5 Hook recognises the public simulator (H2) — REDUCE | done | Public rehearsals run from a fresh one-off clone (`Rehearser`), funded by a PoolManager borrow that reverts with the rest. H1/H2 now caught on both paths. Third parties' own actor still not reproduced (task 10 stays deferred). Done 2026-11-28. |
| 34 | L6 Registry tests one standard shape — REDUCE | done | `recordCanonical` rehearses 4 shapes (full range, narrow band at the price, small size, large size); `latest` = worst shape, UNVERIFIED if any shape missing/stale. Done 2026-11-28. |
| 35 | L7 PASS stays valid ~150 blocks — REDUCE | done | Registry window capped at 300 blocks (`MAX_WINDOW`), recommended default 30; adapter has its own immutable `maxAge` (1..300) and reads `latest(id, maxAge)`. Done 2026-11-30. |
| 36 | L8 Lender valuation reverts when a hook turns bad — CLOSE | done | Non-reverting `tryQuote` (status 0 ok / 1 unknown position / 2 unverified-stale / 3 blocked + verdict); `quoteProtocolFees` stays fail-closed. Done 2026-11-30. |
| 37 | L9 Safe hooks blocked as proxies — SAFE-SIDE | done | Measured on 134 real mainnet hooks (docs/REAL_HOOKS.md): 9 of 119 safe hooks wrongly T3 (BunniHook, EulerSwap x7, BDeFiHook). Built owner-only `setDelegateOk(poolId)` override (bare DELEGATECALL only, never slot/beacon/clone/7702). Done 2026-11-30. |
| 38 | L10 Hooks that pull tokens from the sender — REDUCE | done | Same funding fix: the one-off rehearser borrows both tokens (capped by PoolManager holdings) and approves the hook. Done 2026-11-28. |
| 39 | L11 Extreme-price pools read BLOCK — CLOSE | done | Standard liquidity is sized from the pool's price (`sizedLiquidity`): the larger token amount is about the target (1e18 / 1e12 / 1e21) at any price, so amounts fit int128 and never round to nothing. Done 2026-11-30. |

## G. Verify before coding
| # | Task | Status | Notes |
|---|---|---|---|
| 20 | Simulator through real PositionManager so hook sees same caller? | done | Answered from source in VERIFY.md (V-01, V-02): unlock + `modifyLiquiditiesWithoutUnlock`, no funding; fork-confirmed in task 3 |
| 21 | Unichain Sepolia v4 addresses (PoolManager, PositionManager) | done | VERIFY.md V-04, deployments/unichain-sepolia.json; code confirmed on-chain |
| 22 | Revert IPositionFeeQuoter semantics | done | view-only, fees-only → adapter stays small |
