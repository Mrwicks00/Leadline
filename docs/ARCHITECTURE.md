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

## 7. LeadlineVaultHook — the main hook [implemented, Phase 4]
`src/vault/LeadlineVaultHook.sol` (BaseHook + ExitRehearsal + Ownable), share token `src/vault/LeadlineShares.sol`.
- **One pair per vault.** All positions are PositionManager NFTs **owned by the hook contract**; idle funds sit in the hook.
- **Its own pool(s):** the vault is the hook of its home pool(s) for the pair. Permissions: `beforeInitialize` (pair must match), `beforeAddLiquidity` / `beforeRemoveLiquidity` (only if `sender == PositionManager` and `PositionManager.msgSender() == vault`): outside LPs can't add. The home pool is entered like any other target and passes the same gate (the vault is T2 by its own inspector: it has an owner; haircut 0).
- **Depositors** (`deposit`, `withdraw`): shares = claims on liquidity units, in kind, no spot (V-07). First deposit goes idle and mints `INITIAL_SHARES`. Fees are swept to idle before every share change. Native ETH supported (excess refunded). Fair share pricing therefore lives in `deposit`/`withdraw`; the hook callbacks enforce that nobody else can touch the vault's pools.
- **Curator** (`enter`): gate, all in the same transaction: pair, `MAX_POSITIONS` (4), rate limit (`minBlocksBetweenEntries`) → `inspector.inspectAndCache` → **rehearsal as the vault** of exactly this MINT and its DECREASE exit (`_rehearse` inherited from ExitRehearsal: same sender, same `msgSender()`, same tokenId, same hookData, same amounts) → verdict at `toleranceBps` must be PASS, else `ExitUnsafe(verdict)`; tier T3 never, T2 only within `t2CapBps`, else `TierNotAdmitted(tier)` → real MINT with cost bounded by rehearsal + `slippageBps` → per-target book exposure ≤ `maxPositionBps` of book TVL (book = entry cost, never spot).
- **Exits** (`exit`, curator or owner, never rate limited): DECREASE (the rehearsed path) to zero, then BURN of the now-empty NFT (BURN with zero liquidity never calls the hook). Depositor withdrawals also use DECREASE. So every exit the vault ever performs is the path that was rehearsed and passed.
- **Curator powers:** only mint into vault-owned positions and exit them back to idle. No arbitrary calls, no transfer to any address except a withdrawing depositor's receiver. Owner can replace the curator.
- **Probes (limit 1, Phase "L1"):** `probe(index)` (permissionless) rehearses the exit of the WHOLE current liquidity of an existing position, as the vault, on the real aged position and real tokenId, then reverts (`ExitRehearsal._probe`, MODE_PROBE). The reference amounts (what a hook-free exit pays at the current price) come from the pure helper `ExitMath` via staticcall. A failing probe sets `quarantined`; a passing one clears it. `deposit` and `enter` revert `Quarantined(i)` if any position is quarantined and `ProbeStale(i)` if any position wasn't probed (or entered) within `probeMaxAge` blocks, so new money only ever buys into positions whose real exit was just checked. Withdrawals and exits are never blocked by this.
- **First tranche + probation:** a target pool is capped at `firstTrancheBps` of book TVL until it holds a position that survived `probationBlocks` and passed a probe after that; then the cap is `maxPositionBps` (default plan 10% / 25%).
- **Owner** is an immutable address (no OZ Ownable) that can replace the curator and use the emergency exit.
- **Withdrawals never get stuck (limit 2):** `withdraw` sweeps fees and exits every position ONE AT A TIME, each in its own gas-capped self-call (`slice`, no returndata copied). A slice counts as blocked if the hook reverts, burns the cap, or pays less than the same-instant reference amount (`ExitMath`) beyond the tolerance (`Haircut`). A blocked slice is not lost and not pushed onto others: it becomes the leaver's claim (`claims[tokenId][receiver]`, `Position.earmarked`), the leaver is paid the rest immediately, and `claim(tokenId, receiver, acceptHaircut)` pays it when the hook allows (`acceptHaircut = true` lets the leaver knowingly take a fee instead of waiting forever). Share maths uses effective liquidity `L - earmarked`, so earmarking never dilutes holders. `exit()` removes effective liquidity and burns the NFT only when nothing is earmarked.
- **Rehearsal engine behind a DELEGATECALL (decided 2026-11-25):** the vault runs `RehearsalEngine` (deployed by its constructor, immutable address, no storage of its own) by delegatecall, so hooks see the vault as sender and `msgSender()`, exactly as in a real move, while the vault's runtime stays under EIP-170. Consequences: our own inspector reads the vault as **T3** (it cannot tell an immutable delegate from a proxy), and the gate skips the tier check for the vault's own home pool (the rehearsal as the vault still runs). The engine runs with the vault's full authority while it executes: it is part of the code to review as if it were the vault.
- **Size:** 23.1 KB of the 24.576 KB limit (via_ir, 1 optimizer run, this file only); the engine is 8.8 KB separately. To fit: the rehearsal engine lets the vault drop unused features (burn encoding, selector decoding, claims), the 26-word report is copied without the ABI coder (`REPORT_WORDS`, guarded by a unit test), and the pure price maths lives in `ExitMath`.

## 8. RevertFeeQuoterAdapter [implemented, Phase 5]
`src/adapters/RevertFeeQuoterAdapter.sol`, interface `src/interfaces/IPositionFeeQuoter.sol` (our own file, written from the public signature only; Revert is BUSL, nothing copied).
- `quoteProtocolFees(tokenId, grossFees0, grossFees1) view → (owed0, owed1)`. Resolves the pool from the tokenId via `PositionManager.getPoolAndPositionInfo`, reads `registry.latest(poolId)`.
- **Fresh PASS:** `owed = ceil(gross × haircutBps / 10_000)` per token, using the worst haircut measured in the stored rehearsal (usually 0; at most the registry's tolerance). Rounds toward more fees owed (conservative for valuation). Assumes the hook's cut applies proportionally to fees: a stated limit.
- **Anything else reverts (fail closed):** `Blocked(poolId, verdict)` for BLOCK_FEE / BLOCK_LOCK / BLOCK_ADD / BLOCK_RISK / BLOCK_FAILED; `Unverified(poolId)` for never recorded or stale; `UnknownPosition(tokenId)` for a tokenId that was never minted or is burnt. A fee number can't express a lock or principal haircut, so we never return one that looks safe.
- **Registering:** a lender that wants an explicit trusted quoter per hook registers this one contract for each hook address; it resolves the pool itself.
- **Consequence (THREAT_MODEL):** if a hook later turns BLOCK or the verdict goes stale, the lender's valuation of already-admitted positions reverts until someone calls `registry.recordCanonical(key)` (permissionless). That is the intended fail-closed behaviour, but it is also a way a hook can make a lender's valuation revert (by turning hostile).

## Off-chain
- **9. Curator bot** (TypeScript/viem): watches target pools, asks for verdicts, calls `rebalance`. Demo driver.
- **10. Owner-context fork checker** — only if task 2 proves it's needed: off-chain fork sim that impersonates the real position owner to close the hostile-hook gap.

## Flows
**Admission:** bot → `VerdictRegistry.record(target)` → simulator reverts w/ report → inspector tiers → stored. Bot → `vault.rebalance(target, amt)` → vault checks verdict (PASS, fresh, codehash match) [+ optional live re-sim] → moves liquidity or reverts `ExitUnsafe(verdict)`.

**Depositor:** `deposit(amount0, amount1)` → shares priced without spot → vault adds to own pool / holds idle. `withdraw(shares)` → pro-rata from own pool + target positions.
