<p align="center">
  <img src="docs/assets/leadline-logo.png" alt="Leadline" width="460">
</p>

<p align="center"><b>A vault for Uniswap v4 that checks it can get its money out of a pool before it puts money in.</b></p>

UHI11 hookathon · Active Management & Curation · Project ID **HK-UHI11-1301** · Unichain Sepolia · by Lycantho

## The problem

Uniswap v4 lets anyone attach a hook to a pool. A hook is a small contract that runs when people swap, add liquidity or remove liquidity. Most hooks are fine. Some are not. A hook can keep part of everything you withdraw, or make the withdrawal fail, or act honest at first and change later.

Vaults and curator bots pick the pools they put depositors' money in. Most of them look at the hook's permission flags. A flag only tells you the hook has a remove callback. It does not tell you what you get back when you withdraw.

If the curator picks the wrong pool, the depositors pay for it.

## What Leadline does

Before the vault puts money in a pool, it tries the pool. It adds liquidity, removes it, and measures what came back and what the hook kept. Then it reverts everything, so nothing is spent and the pool is not touched. If the withdrawal gives back less than it should, or fails, the vault does not go in.

The curator still chooses the pool, the amount and the timing. It cannot skip the check, because the vault runs the check itself in the same transaction as the move.

## The parts

| Part | What it does | Folder |
|---|---|---|
| Simulator | Runs the deposit and the withdrawal and reports what came back | `src/simulator` |
| Inspector | Reads a hook's bytecode and gives it a tier, T0 to T3 | `src/inspector` |
| Registry | Public record of the latest result for each pool | `src/registry` |
| Vault | The curated vault. It re-checks every move itself | `src/vault` |
| Revert adapter | Answers Revert's lender about fees, using the registry | `src/adapters` |
| Curator bot | Keeps results fresh, enters only pools that pass, probes old positions | `bot` |
| Website | Pick a pool, see the result | `app` |

The vault is also a v4 hook itself. It has its own pool, and it uses the hook callbacks so that only the vault can add or remove liquidity there.

## How the vault protects depositors

- The curator can only use pools the owner approved. It picks amounts and timing, nothing else.
- On entry the vault repeats the rehearsal itself. Real moves run with the same gas limit as the rehearsal, so a hook can't tell them apart.
- Positions get probed as they age. If a probe fails, the position is quarantined and new deposits stop until the exit works again.
- Every deposit and withdrawal is compared with what a hook-free move would give. If a slice pays less, it is not taken silently.
- One stuck position can't block everyone. The person withdrawing gets the rest, and the stuck part becomes a claim they can redeem later.
- There are position caps, and a small first amount into any new pool.
- Shares are a slice of the vault's positions. They are never priced from the spot price.

## What I tested

190 contract tests pass. Most of them run on a fork of the real Unichain Sepolia contracts.

- Unit tests and fuzz tests.
- Four invariants: nobody withdraws more than they put in, the curator holds nothing, every position is in an approved pool, and everyone can always leave. The biggest run was 1,200 random calls for each one.
- Hostile hooks I wrote to attack it: a hook that is honest only to one caller, one that charges only small amounts, a time bomb, an admin who turns a fee on later, an upgradeable proxy, a gas burner, a huge revert data bomb, a reentrant hook, and one that tells a rehearsal from a real move by checking the gas left. That last one got through my first version. I fixed it and kept the test.
- The curator bot has 12 tests and ran live against the deployed contracts.

## Real hooks

I ran the full rehearsal on about 117 real hooks from the Uniswap hooklist, on local forks of Ethereum and Unichain. On Ethereum, 18 of 57 passed. Three of them have a return-delta flag and still paid out in full. I also scanned 134 real hooks with the inspector. Nine safe hooks were wrongly marked as proxies, so the vault owner has an override for hooks whose only warning sign is a plain delegatecall.

These ran on fresh pools I created, not on live pools with liquidity. The names, addresses and results are in [`docs/REAL_HOOKS.md`](docs/REAL_HOOKS.md). A list of hook addresses you can try is in [`docs/HOOK_ADDRESSES.md`](docs/HOOK_ADDRESSES.md).

## Live on Unichain Sepolia

| Contract | Address |
|---|---|
| Vault (LeadlineVaultHook) | [`0x624De81C19e4b2C2E46945424FEf8A4c6e45aA00`](https://unichain-sepolia.blockscout.com/address/0x624De81C19e4b2C2E46945424FEf8A4c6e45aA00) |
| Verdict registry | [`0xE8c17a51A79C10B4E91B69d8958A8441a72AD6F4`](https://unichain-sepolia.blockscout.com/address/0xE8c17a51A79C10B4E91B69d8958A8441a72AD6F4) |
| Exit simulator | [`0x440F1D0CDf1477f123781c56f8B0A797B7de1604`](https://unichain-sepolia.blockscout.com/address/0x440F1D0CDf1477f123781c56f8B0A797B7de1604) |
| Hook inspector | [`0xe8b716ce7e776E45982775575955bCA77A82829F`](https://unichain-sepolia.blockscout.com/address/0xe8b716ce7e776E45982775575955bCA77A82829F) |
| Exit math helper | [`0x92ED6528ddD832384FA3439CD6DD28BD78b72E07`](https://unichain-sepolia.blockscout.com/address/0x92ED6528ddD832384FA3439CD6DD28BD78b72E07) |
| Revert fee adapter | [`0xbD0436733498b56A45EEB8C106843eC7D39356b0`](https://unichain-sepolia.blockscout.com/address/0xbD0436733498b56A45EEB8C106843eC7D39356b0) |
| Demo hook: plain | [`0x84201fdf3B02D9EA0cC557239b35d66aAae00300`](https://unichain-sepolia.blockscout.com/address/0x84201fdf3B02D9EA0cC557239b35d66aAae00300) |
| Demo hook: 5% exit fee | [`0x9eca6C7A3bd065b60AB24BCD7451cE69cf060101`](https://unichain-sepolia.blockscout.com/address/0x9eca6C7A3bd065b60AB24BCD7451cE69cf060101) |
| Demo hook: exit lock | [`0xfc6b3527E120D64De41eDE7aa055C42492dd4200`](https://unichain-sepolia.blockscout.com/address/0xfc6b3527E120D64De41eDE7aa055C42492dd4200) |
| Demo hook: admin switch | [`0x5bBbab44BaE1C00b1415A0C3037Dc719e8c24101`](https://unichain-sepolia.blockscout.com/address/0x5bBbab44BaE1C00b1415A0C3037Dc719e8c24101) |
| Demo token LLA | [`0x84469494a79537902b9B9c8Be5331380b6CD897d`](https://unichain-sepolia.blockscout.com/address/0x84469494a79537902b9B9c8Be5331380b6CD897d) |
| Demo token LLB | [`0xAF9feA41786a72089D5e34237C18cD4d1b14Cd9d`](https://unichain-sepolia.blockscout.com/address/0xAF9feA41786a72089D5e34237C18cD4d1b14Cd9d) |

All 12 contracts are verified on the Unichain Sepolia explorer (Blockscout), and also on Sourcify. They were compiled with the repo's `vault` profile (via-IR, runs = 1), so to verify your own copy use `--compilation-profile vault`. Transaction hashes are in `deployments/unichain-sepolia.json`.

The demo uses open-mint test tokens, and one key is both owner and curator. A real deployment would split those roles.

## The website

On the **Unichain Sepolia** tab you pick one of four demo pools, or paste a hook address, and the site runs the real rehearsal and shows what went in, what came back and what the hook kept.

On the **Unichain** and **Ethereum** tabs you can scan any real hook. That reads the hook's code, gives it a tier, and shows its name from the Uniswap hooklist. It is a scan only. The full rehearsal needs a pool and our contracts on that chain, and I only deployed on Sepolia.

## Run it yourself

You need [Foundry](https://book.getfoundry.sh) and Node 20 or newer.

```
git clone --recurse-submodules https://github.com/Mrwicks00/Leadline.git
cd Leadline
cp .env.example .env        # add UNICHAIN_SEPOLIA_RPC (and PRIVATE_KEY if you want to deploy)

forge build
forge test                  # the fork tests use UNICHAIN_SEPOLIA_RPC

cd bot && npm install && npm test        # bot tests. "npm run dry" does one run without sending anything
cd ../app && npm install && npm run dev  # the website on http://localhost:3000
```

To deploy your own copy: `forge script script/Deploy.s.sol --rpc-url $UNICHAIN_SEPOLIA_RPC --broadcast`.

## What it can't do

- A rehearsal shows what happens now. If a hook changes later, the probes and the vault's own checks catch it, but the rehearsal can't see it coming.
- A hook that hides its upgrade in storage can't be seen from its bytecode. The inspector missed 1 of 10 upgradeable hooks I tested.
- Hooks that need their own pool setup fail on a fresh test pool, so they show as blocked even if they are fine.
- I haven't tested live pools with real liquidity yet.
- The curator's emergency exit has no post-check on purpose. A revert there would trap the money.

The full list, with the test behind each one, is in [`docs/THREAT_MODEL.md`](docs/THREAT_MODEL.md).

## More

[`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) · [`docs/THREAT_MODEL.md`](docs/THREAT_MODEL.md) · [`docs/DECISIONS.md`](docs/DECISIONS.md) · [`docs/REAL_HOOKS.md`](docs/REAL_HOOKS.md) · [`docs/DEMO.md`](docs/DEMO.md) · [`docs/HISTORY.md`](docs/HISTORY.md) · slide deck: [`deck/Leadline-deck.pptx`](deck/Leadline-deck.pptx)
