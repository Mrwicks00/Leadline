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


## Phase 7 (task 13): full rehearsal of real hook code
- **Date / chain / block:** 2026-12-01, Ethereum mainnet fork at block 26534576 (public RPC).
- **What this is, honestly:** the REAL deployed hook contracts, rehearsed by our real simulator + inspector + registry (all four standard shapes, both exit paths), against a FRESH pool of two test tokens that we initialise on the fork against each hook. It is **not** a rehearsal on a real pool with liquidity: public RPCs only serve ~5,000 blocks of logs, so the PoolManager's historical `Initialize` events (the only way to enumerate real pools) cannot be read. A hook that needs per-pool setup (registration, allow-lists, specific tokens) rejects our pool (`INIT_FAILED`) or rejects the add (`BLOCK_ADD`): those hooks are NOT judged by this run. To rehearse real pools with liquidity, an archive/log-capable RPC key is needed (owner task 27).
- **Rerun:** `ETH_BLOCK=<latest-8> REAL_HOOKS=1 forge test --match-test test_rehearseRealHooks -vv` (`test/fork/RealHooksTiers.t.sol`; skipped without `REAL_HOOKS=1`).
- **Sample:** 57 hooks from Uniswap/hooklist (Ethereum) with liquidity callbacks.

| Outcome | Count |
|---|---|
| Pool initialised, registry verdict **PASS** | 18 |
| Pool initialised, add rejected (BLOCK_ADD): needs per-pool setup | 6 |
| Hook rejects a plain test pool (INIT_FAILED) | 33 |

### PASS (18 hooks; 7 of them have removal flags)
| Hook | Address | Tier | Removal flags | Worst haircut (bps) |
|---|---|---|---|---|
| VolatilityGuardHookV2 | `0xd08933577167168A997142aF2513f44EF4D1f5dF` | T2 | afterRemove+afterRemoveReturnsDelta | 0 |
| AICEHook | `0xb92062274798F2732DCa315Cf7185884E7295D57` | T2 | afterRemove+afterRemoveReturnsDelta | 0 |
| HaloHook | `0x6965238926a727a4ad6F5836CcA94741eFfFC541` | T2 | afterRemove+afterRemoveReturnsDelta | 0 |
| LauncherHook | `0xa79E9c7077d2c5AC8D9f254c5dB841936b490500` | T1 | afterRemove | 0 |
| FairTradeHook | `0xEDE8EC3dBb11055a736612e174aB7b0b41028Ac0` | T2 | beforeRemove | 0 |
| OneTimeLaunchHookTemplate | `0xE39FF20520E129C42AfA6ef671C4EB06EB1c6840` | T1 | - | 0 |
| UniswapV4Hook | `0xF3268FA91aDF01E2B39bE222B29BeEfB788FE8Cc` | T1 | - | 0 |
| FlywheelV4Hook | `0x9ec5a8Bb6DaAF74aBFD9d19b6Ff24E1CEE1328CC` | T1 | - | 0 |
| AsteroidHook | `0xa2816ED011B3B00df97C013ae9d520e4C0584440` | T2 | - | 0 |
| FairTradeHook | `0x62eE80F068dCe30EA4a275E91BB733fb17fD0aC0` | T2 | beforeRemove | 0 |
| ToshisHook | `0x3Fc630e0208fBe969f111435DaB1a247067D4440` | T2 | - | 0 |
| UniswapV4Hook | `0xe44c28f48CcA1a37CfAb9c1B5F5C4472Cac92840` | T1 | - | 0 |
| OneTimeLaunchHookTemplate | `0x2aC72BAa335A901487a72b8428AdB98104222840` | T1 | - | 0 |
| LauncherHook | `0xa76F2F205d46DF606Da8D4bEF570240288194500` | T1 | afterRemove | 0 |
| UniswapV4Hook | `0x3AD8a34283aF3CC9f0937b941B3966C502516840` | T1 | - | 0 |
| AdaptivePoolPolicyHookV1 | `0x65C3f248393779D124B6112B1dC662F49CB2c8C4` | T2 | - | 0 |
| UpegHook | `0xDCf28422A828147926Ca3f1F2D1AC534A5E4C440` | T2 | - | 0 |
| UniswapV4Hook | `0xd3856a846F1E5E1D4C32145dd2ED4ecD7D0e28CC` | T1 | - | 0 |

### BLOCK_ADD (hook needs per-pool setup; not a judgement of the hook)
| Hook | Address | Tier | Removal flags |
|---|---|---|---|
| EtherRLHook | `0x7fF5A90a5b5E3B5851fcb471BE502329b03E8a44` | T1 | beforeRemove |
| MultiPoolsHook | `0xE758f1c508b399596f87b71db1b3eA69947f0ACC` | T2 | beforeRemove |
| FomoHook | `0x4A80a2b706571C2D562fB1861C8784dDfFc3C8c0` | T2 | - |
| MultiPoolsHook | `0x4514b1ffeD2D4857Ff5A6136d884D7D2Fbab8aCc` | T1 | beforeRemove |
| MultiPoolsHook | `0xFC0096F3D249C31a2EE9f6872Cd92E3F8eCe4acC` | T1 | beforeRemove |
| M0 Tick Range Hook | `0xDe400595199E6Dae55a1bcb742B3Eb249AF00800` | T2 | - |

### INIT_FAILED (names only)
AggHook, BDeFiHook, BunniHook, ClankerHookStaticFee, Claus, DaemonHook, DualPoolHook, EVHKernel, EulerSwap, GenoHook, HalcyonHook, InitialBuyNFTStrategyHook, KilobitHook, LendingHookV4, NoncePoolHookV1, OLYHook, Pangea Multichain Hook, PredicateHook, Psyche, Ring Few CBBTC Hook, Sivo UniswapHook, StablePairHook, StratHook, UniHooks Shared Hook, VolatilePairHook

### What it shows
- At least one real hook with **removal flags and `afterRemoveLiquidityReturnsDelta`** (VolatilityGuardHookV2, AICEHook, HaloHook) is rehearsed through add + both exits and **passes with a 0 bps haircut**: a flag-only scanner would have flagged all three; the rehearsal shows what actually comes back.
- No hook in this sample charged an exit fee or locked exits on a fresh pool. That is NOT evidence that they never do (a hook that charges only established pools or only other callers, H2/H3/H4, is not visible on a fresh pool).
- The two limits above (fresh pool, per-pool-setup hooks) are listed in THREAT_MODEL.


## Phase 7 addendum: Unichain mainnet (chain 130), block 65373844
Same method and same caveat as above (real hook code, fresh test-token pool on a fork; not real pools). Sample: 20 hooks with removal flags + 40 other liquidity-callback hooks from the hooklist (`test/data/real_hooks_unichain_sample.json`). Rerun: `CHAIN=unichain ETH_BLOCK=<head-5> REAL_HOOKS=1 forge test --match-test test_rehearseRealHooks -vv` (uses `MAINNET_RPC` = Unichain from `.env`).

- 60 hooks tried; **49 cannot initialise any pool** (`HookAddressNotValid`: the address bits are inconsistent, e.g. a return-delta flag without its action flag, so no v4 pool can ever use them). 11 initialised.
- Of the 11: **4 PASS** (EnhancedFeeDistributionHookV2, Counter, Aegis v3 Hook, LiquidityPenaltyHook), **4 BLOCK_RISK** (GridHook x4: rehearsal passes, inspector says T3 because of a bare DELEGATECALL: exactly the L9 case, the vault owner can accept it with `setDelegateOk`), **2 BLOCK_ADD** (TornadoHook, one EnhancedFeeDistributionHookV2 instance: the add reverts on a pool they have not been set up for), **1 BLOCK_LOCK** (EMADynamicFeeHook: the exit reverts on our fresh pool; a real pool configured for it may behave differently).
- A first run of this sample without a pinned block read BLOCK_FAILED for 5 hooks; the same hooks rehearsed directly passed. That run was discarded (unpinned fork); results here are from the pinned rerun.
