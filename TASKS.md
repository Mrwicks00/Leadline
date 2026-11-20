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
| 7 | Curator vault hook (shares, hook-owned liquidity, bounded curator, Leadline-gated moves, fair share pricing) | doing | No spot pricing (V-07). **Re-rehearse as itself right before every move (mandatory)** (V-03). Exit only via the rehearsed exit path |
| 8 | Revert adapter (IPositionFeeQuoter, fees only) | todo | Own interface file; Revert is BUSL |

## C. Off-chain
| # | Task | Status | Notes |
|---|---|---|---|
| 9 | Curator bot for demo | todo | |
| 10 | Owner-context fork checker | deferred | Build only if task 24 fails (DECISIONS 2026-11-20) |

## D. Testing
| # | Task | Status | Notes |
|---|---|---|---|
| 11 | Unit, fuzz, invariant tests | todo | Gate unbypassable; simulator leaves no state; share accounting holds |
| 12 | Adversarial tests | todo | Hostile hooks, reentrancy, gas griefing, hookData-dependent hooks |
| 24 | Test: vault rehearsing as itself defeats H2 (LockerAware) | todo | Added 2026-11-20. Pass = hook can't charge the vault's real move while staying honest to its rehearsal. Fail → task 10 becomes todo |
| 13 | Fork tests against real hooks from Uniswap/hooklist | todo | V-10 |

## E. Deployment
| # | Task | Status | Notes |
|---|---|---|---|
| 14 | Unichain Sepolia deploy (mine hook address, verify, record proof) | todo | |

## F. Demo & submission
| # | Task | Status | Notes |
|---|---|---|---|
| 15 | Minimal frontend (pool → exit report; vault view) | todo | |
| 16 | Demo script (pass / block fee / block lock / hostile hook as limit) | todo | |
| 17 | Video — own voice, clean audio | todo | **Owner records.** Claude Code prepares talking points (not a word-for-word script) in docs/submission/ |
| 18 | README: architecture, threat model, limitations, integration | todo | |
| 19 | Atrium progress updates (2) + final submission | todo | **Owner submits.** Claude Code drafts the text in docs/submission/. Use HK-UHI11-1301 |

## H. Housekeeping (added 2026-11-20)
| # | Task | Status | Notes |
|---|---|---|---|
| 25 | git init + first commit; commit after every phase | done | Phase 0, 2026-11-20. `lib/` = submodules at pinned commits |
| 26 | Restore project README (forge init overwrote it) | done | Checked: content correct (status, docs list, commands). Committed unchanged |
| 27 | RPC key in `.env` for more fuzz runs | todo | **Owner action.** Public RPC limited fuzz to 8 runs |
| 28 | Funded deployer key in `.env` for Unichain Sepolia | todo | **Owner action.** Needed for task 14 |

## G. Verify before coding
| # | Task | Status | Notes |
|---|---|---|---|
| 20 | Simulator through real PositionManager so hook sees same caller? | done | Answered from source in VERIFY.md (V-01, V-02): unlock + `modifyLiquiditiesWithoutUnlock`, no funding; fork-confirmed in task 3 |
| 21 | Unichain Sepolia v4 addresses (PoolManager, PositionManager) | done | VERIFY.md V-04, deployments/unichain-sepolia.json; code confirmed on-chain |
| 22 | Revert IPositionFeeQuoter semantics | done | view-only, fees-only → adapter stays small |
