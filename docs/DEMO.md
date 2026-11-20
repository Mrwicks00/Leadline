# Demo and submission

## Demo script (task 16) — on Unichain Sepolia
1. **Setup:** vault with depositors; curator bot running; three target pools: Normal, ExitFee, ExitLock (+ the hostile hook).
2. **Pass:** bot asks for a verdict on the Normal pool → PASS → rebalance succeeds. Show the exit report (amount back, hook cut = 0, no revert). Point out Normal *has* removal flags, so flag-only tools would have refused it.
3. **Block fee:** bot tries the ExitFee pool → report shows the hook's cut → `rebalance` reverts on-chain (`ExitUnsafe(BLOCK_FEE)`).
4. **Block lock:** bot tries the ExitLock pool → remove reverts in rehearsal → blocked.
5. **Real hooks:** exit reports for real hooks from the hooklist (task 13) — real-world output, not just our mocks.
6. **Limit, shown honestly:** the hostile hook. Show what's caught and what isn't, and how the inspector/freshness rules respond.
7. **Revert adapter:** `quoteProtocolFees` returning the fee part from a stored report.

rsETH framing: a rebuilt scenario of automation entering a hostile-hook pool, presented as unsafe integration — not a replay of stolen funds and not an exit-logic exploit.

## Video (task 17)
- Owner's own voice, clean audio (external mic, quiet room, noise reduction). Not a read-aloud AI script.
- Problem (30s, evidence) → live demo → limits → integration.

## README for judges (task 18)
Architecture diagram · threat model + hostile-hook table · limitations · how to integrate (curators, vaults, Revert adapter) · deployed addresses + verification links · test instructions · evidence links.

## Atrium (task 19)
Two progress updates + final submission, all with Project ID **HK-UHI11-1301**. Final submission 2026-12-03 23:59 PST.

## Deployment proof (task 14)
Mined hook address, deploy txs, verified contracts on the explorer, recorded in `deployments/unichain-sepolia.json` and the README.
