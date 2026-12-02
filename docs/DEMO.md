# Demo and submission

## Demo script (task 16): Unichain Sepolia, live

**Before recording (2 minutes):** `cd bot && npm run once -- --config config.sepolia.json` so every position was probed recently (the book then shows "last probed: N blocks ago" with no overdue note). `cd app && npm run dev`, open http://localhost:3000. Owner key (deployer) in `.env` for the flip step.

1. **The thesis (hero).** The page opens already sounding the *plain hook*: **Clear to enter**. Say: it has removal callbacks, so a flag-only scanner would refuse it; the rehearsal shows 1.0000 in, 0.9999 back (rounding), hook kept nothing.
2. **Block fee.** Click *5% exit fee*. Stamp turns **Shoal**: put 100 in, get 95 out. The rod shows the hatched stretch the hook kept. Say: the vault will not go in.
3. **Block lock.** Click *Exit lock*. **Reef**: the withdrawal reverts, money would be stuck.
4. **Honest today, hostile tomorrow.** Click *Admin switch*: it passes (its fee is 0). Then in a terminal: `cast send <hookAdminFlip> "setFee(uint256)" 2000 --private-key $PRIVATE_KEY --rpc-url $UNICHAIN_SEPOLIA_RPC`. Click *Admin switch* again: **Shoal, 20%**. Say: the entry rehearsal alone could not have known; this is why the vault also probes.
5. **The vault protects itself.** Run the bot (`npm run once -- --config config.sepolia.json`): the log shows the probe, the quarantine, `Quarantined(...)` from the vault's own gate for new entries, and the exit. Scroll to **The vault's book**: the position's status. Then reset: `setFee(0)`.
6. **Real hooks.** On the page, click the *Unichain* tab and scan *BunniHook* (a real hook, name from the Uniswap hooklist): tier T3 because of a delegatecall, while the hooklist says it is not upgradeable. Then *Ethereum*, scan *Claus*: a real proxy, T3. Scans read the hook's code only. Then open `docs/REAL_HOOKS.md`: 18 real Ethereum hooks passed the rehearsal, 7 of them with removal flags and 3 with return-delta flags at 0 bps. Say clearly: real hook code on fresh pools; live pools with liquidity are the next step.
7. **Revert adapter.** `cast call <adapter> "tryQuote(uint256,uint128,uint128)(uint8,uint8,uint256,uint256)" <tokenId> 1000000000000000000 1000000000000000000 --rpc-url $UNICHAIN_SEPOLIA_RPC` with a vault position's token id: status 0 and the fee numbers for a PASS pool; status 3 (blocked) after the flip.
8. **Limits.** Scroll to *What a sounding cannot see* and read two of them out loud.

rsETH framing: a rebuilt scenario of automation entering a hostile-hook pool, presented as unsafe integration, not a replay of stolen funds and not an exit-logic exploit.

## Video (task 17)
- Owner's own voice, clean audio (external mic, quiet room, noise reduction). Not a read-aloud AI script.
- Problem (30s, evidence) → live demo (steps 1-5) → real hooks and limits → integration.

## Atrium (task 19)
Two progress updates + final submission, all with Project ID **HK-UHI11-1301**. Final submission 2026-12-03 23:59 PST.

## Deployment proof (task 14)
Addresses and tx hashes in `deployments/unichain-sepolia.json` and the README. Explorer source verification: see `docs/HISTORY.md`.
