# Context — why Leadline exists

## The problem
On Uniswap v4 anyone can attach a hook to a pool. Hooks can run code when liquidity is **removed**:
- take a fee on the way out (`afterRemoveLiquidityReturnDelta`)
- keep part of the tokens
- block the withdrawal (revert in `beforeRemoveLiquidity` / `afterRemoveLiquidity`)

Uniswap's own docs warn that removal hooks can permanently lock funds or take the full amount (v4-core issue #561).

Who gets hurt: mostly the **professional systems that manage or lend against LP positions** (curators, vaults, rebalancers, LP lenders), not retail. Before deploying capital they need to know the real exit value, and with an unknown hook they can't. So today they either review each hook by hand or refuse these pools.

## Two kinds of curator (scope)
- **Lending curators** (Gauntlet on Morpho, Uniswap Earn): spread deposits across lending markets. *Not our user.*
- **Liquidity curators** (Arrakis, Gamma, Steer, UHI11's theme): put deposits into Uniswap pools as liquidity, pick ranges, rebalance. **This is who Leadline serves.**
- Overlap: LP lenders (Revert) need exit value for collateral, so Leadline helps them too.

## Evidence (Signal Ledger: Signals sig-0071–0084, Opportunity opp-05)
All gaps below were confirmed in source code, not marketing.

| Signal | Who | What they do today | Source |
|---|---|---|---|
| sig-0078 | **Revert v4lend** (LP lending + automation) | Admin allowlist per hook + a hand-registered trusted `IPositionFeeQuoter` per hook. Unknown hooks **fail closed**: "Nonzero hooks must have an explicit trusted fee quoter". Production allowlists only RevertHook | `V4Oracle.sol` L205–243, `V4Vault.sol _checkHookAllowed` — github.com/revert-finance/v4lend |
| sig-0079 | **Arcadia** (LP accounts, rebalancers) | Auto-accepts only hooks with **no** remove-liquidity flags; others need a bespoke module, and none exist | `UniswapV4HooksRegistry.sol` L173–213 — github.com/arcadia-finance/accounts-v2 |
| sig-0080 | **Panoptic v2** | Tiers hooks by flag; add/remove hooks case-by-case; remove return-delta hooks unsupported (break position accounting) | panoptic.xyz/docs/contracts/pool-criteria |
| sig-0081 | **Uniswap hooklist** | Swap-safety fields exist; **no exit field**. 730 of 5,271 hooks (14%) set a remove flag; 27 set `afterRemoveLiquidityReturnsDelta` | github.com/Uniswap/hooklist |
| sig-0082 | **Automated LP module (Safe) incident** | Public keeper multicall pushed an LP module into an attacker-made pool with a hostile hook; ~$7.73M rsETH moved (front-run by MEV bot; Kelp froze funds). Sep 15 2026 | Blockaid alert + coverage |
| sig-0083 | **Uniswap docs** | Remove-liquidity hooks can permanently lock funds or take full amounts | github.com/Uniswap/v4-core/issues/561 |
| sig-0084 | **Scanners** (hookscan, hookguard, hook-explorer, Uniswap UI warnings; 6+ tools) | Static permission-bit and pattern checks. **None simulates a withdrawal or sizes an exit fee** | github.com/Bytethebuilder/hookscan |

Other facts:
- **105 hooks** in the registry are upgradeable → simulation alone can't be trusted for them.
- Malicious-hook losses so far hit **traders** (0x classed 54% of hooks as malicious, all swap-side; Sep 14–15 2026 "hooks were a mistake" dispute).
- Related incidents: Bunni ($8.4M, Sep 2 2025), Cork hook (~$11M, May 28 2025), Uniswap StablePair flaw analysis (Oct 1 2026).
- Robinhood Chain launched July 2026 with a wave of new hooks.

### How to frame the evidence (honest)
- rsETH is evidence of **unsafe hook integration by automation**, not proof of an exit-logic exploit. Present it that way.
- No public case yet of an LP losing money specifically to hidden exit logic. Harm is shown on the automation side and in Uniswap's own warnings.
- "Nobody built it" means not found in GitHub, scanners, hookathon repos, or the products checked.

### Why nobody built it
Themes steer builders to strategy hooks, not tools that check other hooks; the problem only got big in 2026; security attention went to swappers; each big player patched it privately; it's hard (flag-reading is easy, faithfully running a withdrawal against a hostile hook isn't); no headline loss yet.

## Prior art we build on (not original)
- Swap-and-revert quoting: **V4Quoter** pattern (revert inside the unlock callback to return data).
- Flag-based hook classification: Panoptic.
- Pool-level reporting: URC-3 (Uniswap Labs). Hook data events: Uniswap Foundation hook data standards.
- **New part:** applying execution-based simulation to *position exit value and exit cost on any hooked pool*, as an on-chain gate a curator must pass.

## Revert integration point (checked in source)
```solidity
function quoteProtocolFees(uint256 tokenId, uint128 grossFees0, uint128 grossFees1)
    external view returns (uint256 owed0, uint256 owed1);
```
- `view` → can't simulate. It can only return a result computed earlier (stored verdict).
- Answers only "fees owed". Can't express lock or principal haircut.
- BUSL → write our own interface file.
- Framing: **our simulator produces the verdict; a small adapter feeds Revert the fee part.** Never say "drop-in, no changes needed".

## Hookathon
- UHI11, Atrium Academy. Theme categories: Vault & Token-Gated Hooks, Curated LP Network Hooks, Auto-Rebalancing Hooks, Performance & Strategy Hooks.
- Leadline fits as a **vault hook with a curator** (Vault + Auto-Rebalancing), with the exit gate as the part nobody else has.
- Registered 2026-11-17. Project ID **HK-UHI11-1301**. Two progress updates, then final submission due 2026-12-03 23:59 PST.
- Judges: Uniswap Foundation + VCs. Large field (UHI9: 98 projects, ~8 winners).

### Rubric — 5 categories, 0–5 each
Original · Execution · Impact · Functionality · Presentation (own voice).
- Execution rewards real hook use: **hook callbacks, `BaseHook`, `getHookPermissions`**. That's why Leadline ships inside a hook, not as a standalone simulator.
- Originality 5 = no precedent. Our honest estimate before build: Original ~3.5–4, Impact ~3–3.5. Impact rises with real integrations and real-hook fork output.

### Past feedback to act on
| Event | Score | Lesson |
|---|---|---|
| UHI10 HomeComing | 3.825 (O4 E4 I3.5 F4.5 P2.5) | No real venue → testnet pass-through. **Grainy audio, pitch read as AI-generated.** → own voice, clean audio; show real integrations |
| UHI9 Premium Yield Hook | 4.0 (O4 E4.5 I3 F4.5 P4) | Impact lowest; **realized IL read from slot0 (needs TWAP)** → no spot pricing |
| Somnia Threshold | not top 10 | All triggers pointed at own DemoVault, no real integration → **run on real hooks (task 13)** |

## Competitors in UHI11 (checked 2026-11-17)
- **Ranti** — scores curators against holding, pays only above it. github.com/Oluwatomilola/UHI11-Ranti
- **Darwin** — ranks curators and moves capital to the best. github.com/Manuel-dev01/darwin
Neither checks exit safety of target pools. Leadline does not grade curators.

## Registered description (as submitted)
> Leadline tells a curator what will actually happen to their capital on exit, before they deposit it into a hooked Uniswap v4 pool.
>
> Hooks can run code when liquidity is removed: charge an exit fee, keep part of the tokens, or block the withdrawal. Today, LP managers and lenders handle this by hand. Revert reviews every hook and registers a custom fee quoter for it, Arcadia and Panoptic refuse pools with removal hooks, and Uniswap's hook registry has no field for exit behaviour. About 14% of hooks (730 of 5,271) can run code on removal, and existing scanners only read permission flags.
>
> Leadline simulates the deposit and withdrawal through the real PositionManager path and reports the real amount returned, the hook-taken delta, and whether removal can revert. Rebalancers and vaults call it as an admission gate before moving liquidity, with a fee adapter for Revert's IPositionFeeQuoter. The demo shows a curator's rebalancer allocating to a normal hook, then being stopped from entering a pool with a hidden exit fee and one with a withdrawal lock.

Every claim in it is a commitment the build must meet.

## Name
A leadline is the weighted rope sailors drop to measure depth before steering in. Know the pool before your money goes in.
