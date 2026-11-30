# Leadline

UHI11 Hookathon (Active Management & Curation) · Project ID **HK-UHI11-1301**

A curated liquidity hook whose curator can't move depositor money into a pool it can't safely exit.

Before liquidity moves into a hooked Uniswap v4 pool, Leadline rehearses the deposit and withdrawal (then reverts) and reports what actually comes back: amount returned, the hook's cut, and whether removal can revert.

## Status
- Section A (proof) passed. Phase 1: `ExitSimulator` rehearses deposit + decrease/burn exits. Phase 2: `HookInspector` tiers hooks (opcode-level upgrade scan). Phase 3: `VerdictRegistry` publishes per-pool verdicts. Phase 4: `LeadlineVaultHook` — curator moves gated by an in-transaction rehearsal as the vault; spot-free shares. Phase 5: `RevertFeeQuoterAdapter` (fees only, fail closed). Limit fixes under way: probes + quarantine, and withdrawals that never get stuck (blocked slices become claims). 183 tests green (115 on a pinned Unichain Sepolia fork). See `docs/HISTORY.md`.
- Build list: `TASKS.md`. Order of work: `docs/BUILD_ORDER.md`.

## Docs
Start with `CLAUDE.md`. Details live in `docs/`: CONTEXT (problem, evidence, rubric), ARCHITECTURE, PROOF_PLAN, VERIFY, THREAT_MODEL, DECISIONS, DEMO, BUILD_ORDER, HISTORY.

## Commands
```
forge build
forge test -vvv
forge test --match-path "test/proof/*" --fork-url $UNICHAIN_SEPOLIA_RPC -vvv
```

## Evidence
Research ledger: Signal Ledger (Signals sig-0071–0084, Opportunities opp-05).

> Task 18 replaces this with the full judge-facing README (architecture, threat model, limitations, integration).
