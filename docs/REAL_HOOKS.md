# Real hooks

Phase 7 (task 13) will extend this file with full rehearsals on real pools. This first section is the **L9 inspector
measurement** (task 37, 2026-11-30): what tier does our bytecode inspector give to real, listed hooks?

## L9: inspector tiers on 134 real Ethereum-mainnet hooks
- **Source:** Uniswap/hooklist, `hooks/ethereum/*.json` (metadata field `properties.upgradeable` is the listed ground truth). Sample: all 5 hooks with `afterRemoveLiquidityReturnsDelta`, all 10 listed as upgradeable, 119 random others (seed 11). Sample file: `test/data/real_hooks_ethereum_sample.json`.
- **How to rerun:** `ETH_BLOCK=<latest-8> REAL_HOOKS=1 forge test --match-contract RealHooksTiersTest -vv` (public RPC only serves the last ~100 blocks; skipped without `REAL_HOOKS=1`). Run at block 26,528,288.
- **Result:** T0 74 · T1 22 · T2 20 · T3 18 (no hook without code).

| Finding | Count | Detail |
|---|---|---|
| Safe hook tiered T3 (wrongly blocked as a proxy) | **9** of 119 non-upgradeable | BunniHook, BDeFiHook, 7 × EulerSwap: all have a bare DELEGATECALL (to a library / immutable implementation) and **no** EIP-1967 slot, beacon, clone or 7702 shape |
| Listed upgradeable hook NOT tiered T3 (missed) | **1** of 10 | EVHKernel: T2 (has `owner()`); an admin-controlled upgrade pattern that is not a bytecode signal. Known limit: the inspector cannot see storage-based upgradeability |
| Listed upgradeable hooks correctly T3 | 9 of 10 | EIP-1967 slot + DELEGATECALL |
| Return-delta hooks | 5 | 4 × T2 (VolatilityGuardHookV2, AICEHook, HaloHook, KilobitHook), 1 × T3 (Claus, a real proxy) |

**Decision (see DECISIONS 2026-11-30):** 9 of 119 (7.6%) safe hooks, including BunniHook, are wrongly blocked, so the owner override is justified and was built: `LeadlineVaultHook.setDelegateOk(poolId, true)` lets the owner accept a hook whose ONLY signal is a bare DELEGATECALL/CALLCODE; the hook is then treated as T2 (haircut cap applies) and the rehearsal, probes and post-checks all still run. It never applies to EIP-1967 slot/beacon, minimal-proxy, EIP-7702, no-code or oversized code.
