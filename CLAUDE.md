# CLAUDE.md — Leadline

Read this file first, every session. Then read `TASKS.md`, then `docs/HISTORY.md` (last entry), then whatever doc the current task points to.

## What this is
Leadline is a **curated liquidity hook for Uniswap v4 whose curator cannot move depositor money into a pool it can't safely exit.**

Before liquidity moves into a hooked v4 pool, Leadline **rehearses the deposit and the withdrawal, then reverts**. It reports what actually comes back: the amount returned, the hook's cut, and whether removal can revert. Rebalancers and vaults use the report as an admission gate. Leadline is a rehearsal, not a prediction: it shows what happens if you exit *now*, and it flags hooks that can change later.

- Hookathon: **UHI11** (Atrium Academy × Uniswap), theme **Active Management & Curation**
- Project ID: **HK-UHI11-1301** (needed for every progress update and the final submission)
- Target chain: **Unichain Sepolia**
- Owner: Lycantho (solo). GitHub: mrwicks00

## Doc map
| File | What it holds |
|---|---|
| `TASKS.md` | The only build list, with each task's status |
| `docs/BUILD_ORDER.md` | Phases from Section B to submission, with done-when and STOP points. **Follow this order** |
| `docs/CONTEXT.md` | Problem, evidence, hookathon rubric, past feedback, competitors, the registered description |
| `docs/ARCHITECTURE.md` | Components, data types, verdict rules, call flows |
| `docs/PROOF_PLAN.md` | Section A in detail: test hooks, hostile hooks, pass criteria |
| `docs/VERIFY.md` | Open technical questions to answer **before** coding the part they affect |
| `docs/THREAT_MODEL.md` | Threats, mitigations, and the limits we state openly |
| `docs/DECISIONS.md` | Dated decisions log. Append, never rewrite |
| `docs/DEMO.md` | Demo script, video rules, submission checklist |
| `docs/REAL_HOOKS.md` | Results on real hooks (created in Phase 7) |
| `docs/HISTORY.md` | One entry per session: what shipped, what was learned, what's next |

## Hard rules
1. **Nothing gets built that isn't in `TASKS.md`.** New work goes on the list first, with the owner's OK.
2. **Proof gate.** Section A (tasks 1–3) must pass before any B–F work starts. If the proof shows a limit, record it in `THREAT_MODEL.md` and `DECISIONS.md`; never hide it.
3. **Verify before coding.** Any assumption in `docs/VERIFY.md` that a task depends on gets answered from source code or a fork first. Write the answer and its evidence (file + line, tx, or test) into `VERIFY.md`.
4. **No surface work.** The core is *execution*: real deposit + real withdrawal through the real v4 path, measured deltas, caught reverts. Reading permission flags alone is what existing scanners do, and it is not the product.
5. **No universal-protection claims.** A simulation shows behaviour now, to this caller. Upgradeable hooks, admin powers, simulation-aware hooks, and hookData-dependent hooks are flagged and stated as limits.
6. **No spot pricing** for vault shares on add/remove. `slot0` alone is manipulable (Arrakis V1 drain class; UHI9 judges also marked down a slot0 read). See `VERIFY.md` V-07.
7. **Revert Finance code is BUSL.** Don't copy it. Write our own `IPositionFeeQuoter` interface file from the signature in `CONTEXT.md`.
8. **Full engineering, always.** Error handling, bounded gas, bounded returndata, try/catch around untrusted hooks, fuzz + invariant tests. Treat every run as one that will ship.
9. **Stop and report** instead of guessing when a verification result contradicts the design. Don't silently redesign.

## Stack (verify versions in V-05)
- Foundry (forge, anvil, cast), Solidity ^0.8.26, `via_ir` only if needed
- `Uniswap/v4-core`, `Uniswap/v4-periphery` (PositionManager, Actions, LiquidityAmounts, HookMiner)
- BaseHook from OpenZeppelin/uniswap-hooks v1.2.1; HookMiner from v4-periphery/test/shared (pins in DECISIONS 2026-11-20)
- Off-chain (curator bot, frontend): TypeScript, viem
- Fork tests: Unichain Sepolia RPC (+ mainnet / Unichain mainnet RPC for real-hook tests in task 13)

## Planned repo layout
```
src/
  simulator/ExitSimulator.sol        # task 4
  inspector/HookInspector.sol        # task 5
  registry/VerdictRegistry.sol       # task 6
  vault/LeadlineVaultHook.sol        # task 7
  adapters/RevertFeeQuoterAdapter.sol# task 8
  interfaces/IPositionFeeQuoter.sol  # own file, not copied
  types/ExitReport.sol
test/
  mocks/hooks/{NormalHook,ExitFeeHook,ExitLockHook}.sol   # task 1
  mocks/hooks/hostile/*.sol                               # task 2
  proof/ProofFork.t.sol                                   # task 3
  unit/ fuzz/ invariant/ adversarial/ fork/
script/  Deploy.s.sol, MineHookAddress.s.sol
bot/     curator bot (task 9)
app/     minimal frontend (task 15)
docs/
```

## Session ritual
- **Start:** read CLAUDE.md → TASKS.md → BUILD_ORDER.md → last HISTORY entry. Resume at the first phase that isn't done.
- **During:** mark tasks `doing` in TASKS.md when you start them. Answer the relevant VERIFY items first.
- **After each phase:** commit to git. **End:** update TASKS.md statuses, append to `docs/HISTORY.md`, append any decisions to `docs/DECISIONS.md`, record new limits in `THREAT_MODEL.md`. Report: what shipped, test output summary, anything that changed the plan.

## Commands (fill in once scaffolded)
```
forge build
forge test -vvv
forge test --match-path test/proof/* --fork-url $UNICHAIN_SEPOLIA_RPC -vvv
```
Env: `.env` holds `UNICHAIN_SEPOLIA_RPC`, `MAINNET_RPC`, `PRIVATE_KEY`, explorer API key. Never commit `.env`.

## Communication
The owner is terse and mechanism-level. Report briefly: results, evidence, decisions needed. No padding.
