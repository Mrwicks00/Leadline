# Leadline curator bot

TypeScript + viem. It never overrides the vault: it asks, and the vault's own gate decides.

Each tick, per target pool: keep the public verdict fresh (`registry.recordCanonical` when UNVERIFIED/stale) -> enter only if the registry says PASS and the owner approved the pool -> ask the vault with an `eth_call` first (a refusal is logged by name, e.g. `ExitUnsafe(BLOCK_FEE)`) -> send `vault.enter`. Then: probe positions older than `probeAtFraction` of the vault's `probeMaxAge`, and exit quarantined ones.

```
cd bot && npm install
cp config.example.json config.json     # fill vault, registry, targets (config.json is git-ignored)
export RPC_URL=...                      # anvil fork or Unichain Sepolia
export CURATOR_PRIVATE_KEY=0x...        # the vault's curator key; never commit
npm run dry      # one tick, no transactions
npm run once     # one tick
npm start        # loop every intervalMs
npm test         # unit tests (mock chain) + viem-layer checks
```
