# Leadline

UHI11 Hookathon · Active Management & Curation · Project ID **HK-UHI11-1301** · Unichain Sepolia (1301)

**A curated liquidity vault for Uniswap v4 whose curator cannot move depositor money into a pool it cannot safely exit.**

Some v4 hooks keep a cut when you withdraw, or never let you withdraw at all. Reading a hook's permission flags does not tell you which. Leadline *rehearses* a real deposit and a real withdrawal through the real PositionManager path, measures what comes back, and reverts. A vault that uses the rehearsal as its gate only enters pools whose exits actually work.

- **Live demo page:** `cd app && npm install && npm run dev`. On Unichain Sepolia: pick a pool or paste a hook address and get an exit report (amount in, amount back, the hook's cut, tier, verdict) from a read-only call against our deployment. On Unichain and Ethereum: scan any real hook's code and see its tier and its name from the Uniswap hooklist (the inspector's bytecode is injected with an `eth_call` state override, so nothing is deployed on those chains).
- **Deployed and used:** contracts below are live; the curator bot ran against them (`bot/LIVE_RUN_2026-12-01.log`).

## How it works

```
 curator bot ──ask──► VerdictRegistry (public verdicts, 4 standard shapes, worst wins, short freshness)
      │                    ▲ rehearses via ExitSimulator (one-off funded actor, reverted) + HookInspector (bytecode tiers)
      ▼
 LeadlineVaultHook ── repeats the rehearsal AS ITSELF inside the same transaction as every move
      │                (same caller the hook will really face), then checks the real move against a same-instant reference
      └─ owner allowlist of pools · caps · probes of aged positions · quarantine · claims instead of stuck withdrawals
```

1. **Simulator:** add liquidity, remove it (both the decrease and the burn exit), read the deltas, revert with a report. Bounded gas and bounded returndata; a hook that burns its gas is a block, not a pass.
2. **Inspector:** reads the hook's bytecode (opcode walk, proxy and delegatecall patterns) and assigns a tier T0-T3.
3. **Registry:** publishes the latest verdict per pool, worst of four standard shapes (full range, narrow band at the price, small and large size), sized from the pool price. A verdict is only fresh for a short window.
4. **Vault:** shares are pro-rata liquidity in kind, never priced from spot. On entry it re-rehearses as itself; real moves run under the same gas cap and call frame as the rehearsal; each withdrawal is checked against what a hook-free exit pays, and a slice that pays less becomes the leaver's claim instead of a silent fee. Probes catch hooks that change after entry (admin flips, age-based fees) and quarantine the position.
5. **Revert adapter:** answers a lender's `quoteProtocolFees` from the registry (fees only, fails closed), plus a never-reverting `tryQuote`.

## What we tested

- **190 contract tests** (Foundry; 115+ on a pinned Unichain Sepolia fork): unit, fuzz, four vault invariants (1,200 random calls each at the largest run), and hostile hooks written to attack the design: sender-aware, locker-aware, hookData-aware, time bomb, upgradeable proxy, gas griefer, returndata bomb, reentrant, age-gated, admin flip, lock switch, partial-size and `tx.origin`-aware, gas-aware. The full table, including what is **not** caught, is in [`docs/THREAT_MODEL.md`](docs/THREAT_MODEL.md).
- **Real hooks:** 134 real Ethereum hooks scanned for tiers (9 safe hooks wrongly flagged as proxies, 1 listed-upgradeable hook missed), and about 117 real hook contracts rehearsed on mainnet forks (Ethereum, Unichain): [`docs/REAL_HOOKS.md`](docs/REAL_HOOKS.md). These ran on **fresh pools of our own**, not on live pools with liquidity.
- **Bot:** 12 unit tests; run on an anvil fork (including the admin-flip story: probe, quarantine, vault refuses new entries, bot exits) and live.

## Limits, stated plainly

A rehearsal is a statement about *now*. A hook that changes later is handled by probes and the vault's own checks, not by the rehearsal. Storage-based upgrades are invisible to a bytecode scan. Hooks that need per-pool setup read as blocked on a fresh pool. Real pools with liquidity are not yet rehearsed. The curator's emergency exit has no post-check on purpose (a revert would trap funds). The demo uses open-mint tokens and one key as owner and curator. Details and the tests behind each: [`docs/THREAT_MODEL.md`](docs/THREAT_MODEL.md).

## Integrate

- **A curator or rebalancer:** call `VerdictRegistry.recordCanonical(key)` then `latest(poolId)`; enter only on `PASS`. Or run the vault: the curator calls `enter` and the vault repeats the rehearsal itself. See `bot/` for a complete loop.
- **A vault:** inherit the rehearsal engine (`src/simulator/ExitRehearsal.sol`) and rehearse as yourself in the same transaction as the move.
- **Revert (lender):** register `RevertFeeQuoterAdapter` as the fee quoter for a hook; use `tryQuote` where a revert would block unrelated valuations.

## Deployed (Unichain Sepolia, 2026-12-01)

| Contract | Address |
|---|---|
| LeadlineVaultHook (vault) | [`0x624De81C19e4b2C2E46945424FEf8A4c6e45aA00`](https://unichain-sepolia.blockscout.com/address/0x624De81C19e4b2C2E46945424FEf8A4c6e45aA00) |
| VerdictRegistry | [`0xE8c17a51A79C10B4E91B69d8958A8441a72AD6F4`](https://unichain-sepolia.blockscout.com/address/0xE8c17a51A79C10B4E91B69d8958A8441a72AD6F4) |
| ExitSimulator | [`0x440F1D0CDf1477f123781c56f8B0A797B7de1604`](https://unichain-sepolia.blockscout.com/address/0x440F1D0CDf1477f123781c56f8B0A797B7de1604) |
| HookInspector | [`0xe8b716ce7e776E45982775575955bCA77A82829F`](https://unichain-sepolia.blockscout.com/address/0xe8b716ce7e776E45982775575955bCA77A82829F) |
| ExitMath | [`0x92ED6528ddD832384FA3439CD6DD28BD78b72E07`](https://unichain-sepolia.blockscout.com/address/0x92ED6528ddD832384FA3439CD6DD28BD78b72E07) |
| RevertFeeQuoterAdapter | [`0xbD0436733498b56A45EEB8C106843eC7D39356b0`](https://unichain-sepolia.blockscout.com/address/0xbD0436733498b56A45EEB8C106843eC7D39356b0) |
| Demo hook: plain | [`0x84201fdf3B02D9EA0cC557239b35d66aAae00300`](https://unichain-sepolia.blockscout.com/address/0x84201fdf3B02D9EA0cC557239b35d66aAae00300) |
| Demo hook: 5% exit fee | [`0x9eca6C7A3bd065b60AB24BCD7451cE69cf060101`](https://unichain-sepolia.blockscout.com/address/0x9eca6C7A3bd065b60AB24BCD7451cE69cf060101) |
| Demo hook: exit lock | [`0xfc6b3527E120D64De41eDE7aa055C42492dd4200`](https://unichain-sepolia.blockscout.com/address/0xfc6b3527E120D64De41eDE7aa055C42492dd4200) |
| Demo hook: admin switch | [`0x5bBbab44BaE1C00b1415A0C3037Dc719e8c24101`](https://unichain-sepolia.blockscout.com/address/0x5bBbab44BaE1C00b1415A0C3037Dc719e8c24101) |
| Demo token LLA | [`0x84469494a79537902b9B9c8Be5331380b6CD897d`](https://unichain-sepolia.blockscout.com/address/0x84469494a79537902b9B9c8Be5331380b6CD897d) |
| Demo token LLB | [`0xAF9feA41786a72089D5e34237C18cD4d1b14Cd9d`](https://unichain-sepolia.blockscout.com/address/0xAF9feA41786a72089D5e34237C18cD4d1b14Cd9d) |

Tx hashes: `deployments/unichain-sepolia.json`. Explorer source verification was rate-limited when we deployed; see `docs/HISTORY.md` for its status.

## Run it

```
forge build && forge test                         # contract tests (fork tests use UNICHAIN_SEPOLIA_RPC from .env)
cd bot && npm install && npm test                 # bot tests;  npm run dry  = one tick, no transactions
cd app && npm install && npm run dev              # the page on http://localhost:3000
forge script script/Deploy.s.sol --rpc-url $UNICHAIN_SEPOLIA_RPC --broadcast   # redeploy (needs PRIVATE_KEY in .env)
```

## Docs

[`CLAUDE.md`](CLAUDE.md) · [`TASKS.md`](TASKS.md) · [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) · [`docs/THREAT_MODEL.md`](docs/THREAT_MODEL.md) · [`docs/DECISIONS.md`](docs/DECISIONS.md) · [`docs/REAL_HOOKS.md`](docs/REAL_HOOKS.md) · [`docs/DEMO.md`](docs/DEMO.md) · [`docs/HISTORY.md`](docs/HISTORY.md)
