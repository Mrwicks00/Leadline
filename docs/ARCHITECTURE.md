# Architecture

Status legend: **[agreed]** = decided with the owner. **[proposed]** = design detail to confirm during VERIFY / proof; change it if evidence says so, and log in DECISIONS.md.

## Overview
```
             depositors
                 │ deposit / withdraw (shares)
                 ▼
     ┌─────────────────────────┐   rebalance(target pool, amounts)   ┌──────────────┐
     │  LeadlineVaultHook (7)  │◄────────────────────────────────────│ Curator bot 9│
     │  BaseHook + vault logic │                                      └──────────────┘
     └───────┬─────────────────┘
             │ gate: verdict for target pool must be PASS + fresh
             ▼
     ┌──────────────────┐  reads   ┌──────────────────┐
     │ VerdictRegistry 6│◄─────────│ HookInspector 5  │ flags, proxy/upgradeable, admin powers → tier
     └───────┬──────────┘  writes  └──────────────────┘
             ▲
             │ ExitReport
     ┌──────────────────┐   unlock / modifyLiquidity / PositionManager path   ┌──────────────┐
     │ ExitSimulator 4  │────────────────────────────────────────────────────►│ v4 PoolManager│ → target hook
     └──────────────────┘   then REVERT with encoded report                    └──────────────┘
             │
     ┌──────────────────────────┐
     │ RevertFeeQuoterAdapter 8 │  view: quoteProtocolFees from stored report (fees only)
     └──────────────────────────┘
```

## 4. ExitSimulator [agreed core, proposed details]
Purpose: for a pool key + amounts, run a real add then a real remove, measure what comes back, revert, and return the report.

Mechanism [proven in Section A]: the simulator calls `PoolManager.unlock` itself; inside the callback it runs the add and the remove as PositionManager actions via `modifyLiquiditiesWithoutUnlock` (so the hook sees `sender = PositionManager`, `msgSender() = caller of the rehearsal`), reads the deltas, and reverts with the encoded report. Add and remove net inside one unlock: no funding, no Permit2, works for native ETH. Direct-PoolManager path kept as secondary; the report says which path ran.

Exit paths [decided 2026-11-20]: rehearse **both** `DECREASE_LIQUIDITY` and `BURN_POSITION` exits (task 23). A hook can tell them apart because burn removes the NFT before `modifyLiquidity`.

Known gaps (THREAT_MODEL): tokens are never actually pulled (hooks using `transferFrom(sender)` aren't exercised as in a real deposit); hooks can't be gas-capped individually, so a phase using ≥90% of its cap is classed as gas exhaustion (BLOCK_FAILED).

Report [implemented in `src/types/ExitReport.sol`]:
```solidity
struct ExitReport {
    Verdict verdict;           // classified at DEFAULT_TOLERANCE_BPS (1); ExitSimulator.classify(report, bps) re-classifies
    Path path;                 // DIRECT | POSITION_MANAGER
    ExitPath exitPath;         // DECREASE | BURN
    PoolId poolId; address hook;
    uint256 added0, added1;        // what the deposit cost (caller delta magnitude)
    uint256 returned0, returned1;  // what the withdrawal paid
    uint256 haircut0, haircut1, haircutBps;
    int256  hookClaims0, hookClaims1;   // change in the hook's ERC6909 claims = the hook's cut
    bool addReverted, removeReverted; bytes4 addRevertSelector, removeRevertSelector;  // hook's own error, unwrapped
    bool outOfGas, returndataTruncated, priceMoved;
    uint256 gasUsedAdd, gasUsedRemove, tokenId; uint64 blockNumber; bytes32 hookCodeHash;
}
```
API: `rehearse(RehearseParams, Path, ExitPath) → ExitReport`; `rehearseBoth(RehearseParams) → (decrease, burn)` on the PositionManager path; `classify(ExitReport, toleranceBps) → Verdict`. `rehearse*` are non-view (they unlock the PoolManager then revert internally); on-chain callers use them in a normal call, off-chain callers use `eth_call`. BURN exists only on the PositionManager path (`BurnNeedsPositionManager`).

Haircut [proposed]: add and remove happen at the same price with no swap between, so the fair round trip returns the deposit minus rounding (a few wei). Anything more is the hook's cut. Compare against `LiquidityAmounts` for the same liquidity at the current `sqrtPriceX96`, with a small rounding tolerance. If the hook moves price inside its callbacks (swap/donate), flag it.

Robustness [agreed in principle]: bounded gas per call into the hook, bounded returndata copy (returndata bombs), native ETH pools, hooks that need `hookData` (caller can pass hookData; empty-hookData behaviour is reported).

## 5. HookInspector [agreed]
On-chain read of the hook:
- permission flags from the address bits (`Hooks.Permissions`), including `afterRemoveLiquidityReturnDelta`, `afterAddLiquidityReturnDelta`, `beforeRemoveLiquidity`, `afterRemoveLiquidity`
- upgradeable detection [decided 2026-11-20]: **on-chain bytecode scan** of the hook (`extcodecopy`): EIP-1967 impl/admin/beacon slot constants, EIP-1167 minimal-proxy prefix, `DELEGATECALL` (0xf4) opcode (walk opcodes, skip PUSH data). Any hit = upgradeable → T3. False positives are accepted. `extcodehash` and the impl slot **can't** detect an upgrade (H5 proved it).
- admin powers [implemented, heuristic]: `owner()` non-zero, ERC-165 `supportsInterface(IAccessControl)`; 30k gas per probe, exactly 32 bytes accepted.
- outputs a risk tier
- [implemented] API: `inspect(hook) view → Inspection`, `inspectAndCache(hook)` (stores the bytecode scan keyed by `codehash`; later inspections of that code cost one SLOAD + probes), `tierOf(Inspection)`, `admits(tier, haircutBps, capBps)`. Code > 24,576 bytes or no code at a non-zero hook → T3. Types in `src/types/Inspection.sol`.

Tiers [proposed]:
| Tier | Meaning | Gate |
|---|---|---|
| T0 | No add/remove permissions | PASS on clean sim |
| T1 | Remove/add callbacks, no return-delta, immutable | PASS on clean sim |
| T2 | Return-delta flags or admin powers, immutable code | PASS only if sim haircut ≤ cap |
| T3 | Bytecode scan hit (proxy / delegatecall) or unknown | BLOCK by default (curator can't override); flagged, not trusted |

## 6. VerdictRegistry [implemented, Phase 3]
Public record of the latest rehearsal + inspector tier per pool: `src/registry/VerdictRegistry.sol`, types in `src/types/Record.sol`.
- **Write (permissionless):** `recordCanonical(PoolKey)` or `record(RehearseParams)`. Each runs `ExitSimulator.rehearseBoth` (decrease + burn) and `HookInspector.inspectAndCache`, combines them, stores a compact 3-slot `StoredVerdict`, and emits `Recorded` plus `ReportsPublished` (the two full `ExitReport`s, for indexers and the frontend).
- **Keyed by (poolId, paramsHash)**, so recording with friendlier amounts or hookData cannot overwrite the canonical verdict (poisoning). `latest(poolId)` reads the **canonical** record: full usable tick range, empty hookData, `CANONICAL_LIQUIDITY = 1e18`. `verdictOf(poolId, paramsHash, maxAge)` reads any other.
- **Read:** `latest(poolId) → (RegistryVerdict, StoredVerdict)`; `latest(poolId, maxAge)` lets the caller pick the freshness window.
- **RegistryVerdict:** `UNVERIFIED` (never recorded, or older than `maxAge`), `PASS`, `BLOCK_FEE`, `BLOCK_LOCK`, `BLOCK_ADD`, `BLOCK_RISK`, `BLOCK_FAILED`.
- **Combining rule (`combine`):** worst rehearsal verdict across the two exits (severity BLOCK_ADD > BLOCK_FAILED > BLOCK_LOCK > BLOCK_FEE); if both PASS but `inspector.admits(tier, haircutBps, t2CapBps)` is false → `BLOCK_RISK` (T3, or T2 over the cap).
- **Freshness** [decided 2026-11-20]: valid only while `block.number − blockNumber ≤ maxAge`. No codehash/impl re-check (can't see proxy upgrades); upgrades are caught by the inspector's bytecode scan at record time. Within `maxAge` a stale PASS is still served (H4): consumers needing certainty re-rehearse (the vault does).
- **No owner, no admin.** Immutable config: simulator, inspector, `defaultMaxAge`, `toleranceBps`, `t2CapBps`. Reentrancy guard (transient).
- Role: a **public signal and a cheap pre-check** for bots, frontends and the Revert adapter. **Not** the vault's defence: the vault re-rehearses itself. Public verdicts are subject to H2 (a hook can be honest to the simulator and charge someone else): stated as a limit.

## 7. LeadlineVaultHook — the main hook [agreed]
- Depositors deposit and get shares; the **hook owns the liquidity**.
- A **curator rebalances within on-chain limits**.
- **Any move into a target pool requires a Leadline PASS.** Blocked on-chain, not flagged in a dashboard.
- `beforeAddLiquidity` / `beforeRemoveLiquidity` on the vault's own pool enforce **fair share pricing** and the safety gate for depositors. **No spot pricing** (see V-07).
- Uses `BaseHook` and `getHookPermissions` (rubric: Execution).

Curator bounds [proposed]: max share of TVL per target pool, max moves per window, slippage cap on each move, curator can't withdraw to itself, emergency exit to the vault's own pool always allowed, owner can replace curator.

Gate-time re-rehearsal [**mandatory**, decided 2026-11-20]: inside `rebalance`, in the same transaction, the vault rehearses the exact move (pool, amounts, hookData, exit path) **as itself**, then does the real move only on PASS. Same sender and `msgSender()` as the real move → H2-type hooks can't single out the rehearsal (proven by task 24). Removes the stale-verdict and front-run windows (H4, rsETH). The vault only ever exits a target position through an exit path that was rehearsed and passed. V-03 measures gas.

## 8. RevertFeeQuoterAdapter [agreed]
- Implements `IPositionFeeQuoter.quoteProtocolFees` (`view`) from the stored report: the hook's fee cut on fees.
- **Fees only.** Can't express a lock or principal haircut. For a lock/BLOCK verdict [proposed]: revert, and document that this would also break valuation of positions already admitted.
- Own interface file. Revert is BUSL.

## Off-chain
- **9. Curator bot** (TypeScript/viem): watches target pools, asks for verdicts, calls `rebalance`. Demo driver.
- **10. Owner-context fork checker** — only if task 2 proves it's needed: off-chain fork sim that impersonates the real position owner to close the hostile-hook gap.

## Flows
**Admission:** bot → `VerdictRegistry.record(target)` → simulator reverts w/ report → inspector tiers → stored. Bot → `vault.rebalance(target, amt)` → vault checks verdict (PASS, fresh, codehash match) [+ optional live re-sim] → moves liquidity or reverts `ExitUnsafe(verdict)`.

**Depositor:** `deposit(amount0, amount1)` → shares priced without spot → vault adds to own pool / holds idle. `withdraw(shares)` → pro-rata from own pool + target positions.
