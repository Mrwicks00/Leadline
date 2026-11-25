# Verify before coding

Answer each item from source code or a fork **before** coding the part it affects. Record: answer, evidence (repo + file + line, or test name / tx), date, and impact on the design.

| ID | Task ref | Question | Status |
|---|---|---|---|
| V-01 | G20 | Can the simulator go through the **real PositionManager** so the hook sees the same `sender` as a real deposit/withdrawal? | **answered + fork-confirmed 2026-11-20** — yes (`ProofFork.t.sol`, 28 tests) |
| V-02 | G20 | How does a PositionManager-path simulation revert cleanly? | **answered + fork-confirmed 2026-11-20** — see below |
| V-03 | B7 | Live re-simulation at gate time inside the vault: feasible, gas cost? | **answered 2026-11-20** (Phase 4) |
| V-04 | G21 | Unichain Sepolia v4 addresses | **answered 2026-11-20** (code confirmed on fork) |
| V-05 | setup | Current dependency versions and where BaseHook lives | **answered 2026-11-20** |
| V-06 | B4 | Measuring the hook's cut exactly | todo |
| V-07 | B7 | Fair share pricing without spot | **answered 2026-11-20** (Phase 4) |
| V-08 | B4 | Native ETH + hookData handling | todo |
| V-09 | B5 | What proxy/admin detection is reliable on-chain | **answered 2026-11-20** (Phase 2) |
| V-10 | D13 | Real hooks to fork-test | todo |
| G22 | B8 | Revert `IPositionFeeQuoter` semantics | **done** |

## Details

### V-01 / V-02 — PositionManager fidelity (the core risk)
Things to check in v4-periphery source:
- `PositionManager.modifyLiquidities(bytes unlockData, uint256 deadline)` calls `poolManager.unlock` itself. The PoolManager can't be unlocked twice, so the simulator **can't** call PositionManager from inside its own `unlock` callback. Confirm.
- Possible design: simulator calls itself via `try this._simulate()`; `_simulate` calls `modifyLiquidities` (MINT_POSITION + SETTLE_PAIR), then (DECREASE_LIQUIDITY/BURN_POSITION + TAKE_PAIR), measures token balances, then **reverts with the encoded report**. The outer call catches and decodes. Confirm this leaves no state.
- Funding: the PositionManager path settles for real, so the simulator needs the tokens (or Permit2 approval). Options: caller supplies tokens; the vault uses its own tokens at gate time (it holds them); test-only deal on fork. Decide.
- Direct path alternative: inside our own `unlock`, add+remove then revert **before** settlement (no tokens needed). But the hook sees `sender = simulator`. Keep it as a secondary path and report which path ran.
- What hooks can see on the PositionManager path: `sender` (= PositionManager), `IMsgSender(PositionManager).msgSender()` (= simulator?), position owner/tokenId. This defines H2 in PROOF_PLAN.
- Permit2 / approvals the PositionManager needs.

### V-03 — gate-time re-simulation
Can `LeadlineVaultHook.rebalance` run the rehearsal on the target pool with its own funds before the real move, within reasonable gas? If yes, stored verdicts become an optimisation and a public signal, not the only defence.

### V-04 — addresses
Unichain Sepolia (chain id 1301 — confirm): PoolManager, PositionManager, StateView, V4Quoter, Permit2, Universal Router. Source: Uniswap's official deployments docs + check code exists at each address on a fork.

### V-05 — versions
Latest `v4-core` / `v4-periphery` tags, Solidity version they need, `BaseHook` location (v4-periphery `src/utils/BaseHook.sol` vs `OpenZeppelin/uniswap-hooks`), HookMiner location, whether `uniswapfoundation/v4-template` is a good scaffold.

### V-06 — measuring the hook's cut
- Caller delta vs hook delta (`afterRemoveLiquidityReturnDelta` returns a `BalanceDelta` that is subtracted from the caller).
- Fees accrued count in the remove delta; for a fresh add+remove there are none, unless the hook donates. Confirm.
- Rounding tolerance for add→remove at the same price.
- Detect a hook that swaps/donates in its callback (price moved between add and remove).

### V-07 — fair share pricing (no spot)
Options to evaluate: proportional minting from vault holdings (manipulable for concentrated ranges?), TWAP/oracle (v4 has no built-in oracle — what's on Unichain Sepolia?), manipulation guard (max deviation between spot and a reference), deposit/withdraw delays. Must defeat the Arrakis-V1-style spot manipulation drain. Write the chosen method + why to DECISIONS.md.

### V-08 — native ETH, hookData
Native ETH pools (`currency0 = address(0)`): settle via `msg.value`/`SETTLE` with native. hookData: simulator accepts and forwards caller hookData; reports if outcome differs between empty and provided hookData.

### V-09 — inspector detection limits
EIP-1967 impl/admin/beacon slots, UUPS `proxiableUUID`, `owner()` probes. List what's detectable and what isn't (e.g. arbitrary `delegatecall` targets, minimal proxies with non-standard slots, selfdestruct-and-redeploy via CREATE2 → codehash check catches). Record the limits in THREAT_MODEL.md.

### V-10 — real hooks for task 13
Pick hooks from github.com/Uniswap/hooklist with remove flags (including some of the 27 with `afterRemoveLiquidityReturnsDelta`) and pools that have liquidity. Record chain, pool id, hook address, and the simulator's output.

### G22 — Revert IPositionFeeQuoter (done 2026-11-17)
`quoteProtocolFees(uint256 tokenId, uint128 grossFees0, uint128 grossFees1) external view returns (uint256 owed0, uint256 owed1)`. View-only, fees-only, BUSL. → Adapter stays small, serves stored reports, own interface file.


---
## Answers (Session 1, 2026-11-20)

### V-05 — versions (answered)
- **v4-core**: only tag is `v4.0.0`; HEAD `bea7f6d1` is 22 commits later, all CI/npm packaging (no `src/` change). Pinned to `59d3ecf5` ("bump to 1.0.2"), the exact commit v4-periphery pins in `lib/v4-core` (`git ls-tree HEAD lib/v4-core` in v4-periphery).
- **v4-periphery**: **no tags**. Pinned to `c6e4754d` (HEAD, 2026-10-26). `PositionManager.sol:2` `pragma solidity 0.8.26`; foundry.toml `solc_version = '0.8.26'`, `evm_version = cancun`.
- **Solidity**: 0.8.26, evm cancun (transient storage needed).
- **BaseHook**: **no longer in v4-periphery** (`find` over the repo finds none; `src/base/` has no hooks dir entry for it). Home is **OpenZeppelin/uniswap-hooks** `src/base/BaseHook.sol` (`pragma ^0.8.26`). Pinned tag **v1.2.1** (`acbd604c`); v1.3.0-rc.0 exists but is a release candidate. Import path: `@openzeppelin/uniswap-hooks/base/BaseHook.sol`.
- **HookMiner**: `v4-periphery/test/shared/HookMiner.sol` (test-only dir, not `src/`). We import it from there in tests/scripts. `HookMinerCreate3.sol` also present.
- **permit2** pinned `cc56ad0f` (periphery's pin). **solmate** `4b47a190`, **openzeppelin-contracts** `dbb6104c` (v4-core's pins). Libraries are plain clones in `lib/` (no root git repo yet, so no submodules).
- **Template**: not used. Plain `forge init` + pinned clones; a template adds nothing for a project this shaped.
- Verified: `forge build` compiles BaseHook + IPositionManager + Hooks together on 0.8.26.

### V-04 — Unichain Sepolia addresses (answered)
Source: https://docs.uniswap.org/contracts/v4/deployments, section "Unichain Sepolia: 1301". Chain id **1301** confirmed with `cast chain-id` against https://sepolia.unichain.org (block 68304454 on 2026-11-20). Code present at every address; PositionManager, StateView and V4Quoter all return `poolManager() = 0x00B036…62AC`; PositionManager `permit2() = 0x0000…8BA3`; `nextTokenId() = 8043` (live use). Full list in `deployments/unichain-sepolia.json`.

| Contract | Address | Code bytes |
|---|---|---|
| PoolManager | 0x00B036B58a818B1BC34d502D3fE730Db729e62AC | 24009 |
| PositionManager | 0xf969Aee60879C54bAAed9F3eD26147Db216Fd664 | 23877 |
| StateView | 0xc199F1072a74D4e905ABa1A84d9a45E2546B6222 | 3531 |
| V4Quoter | 0x572B9cDBcd8c2b8F3Fe849B9d250F35284455d7f | 6118 |
| Permit2 | 0x000000000022D473030F116dDEE9F6B43aC78BA3 | 9152 |
| UniversalRouter | 0xf70536B3bcC1bD1a972dc186A2cf84cC6da6Be5D | 19540 |

The deployed PositionManager bytecode contains the selectors for `modifyLiquiditiesWithoutUnlock(bytes,bytes[])` (0x4afe393c), `modifyLiquidities`, `msgSender()`, `permit2()` (bytecode grep, `cast code`).

### V-01 — can the simulator use the real PositionManager? (answered from source: YES)
Evidence (v4-periphery @ c6e4754d, v4-core @ 59d3ecf5):
1. **Nesting is impossible via `modifyLiquidities`.** `PositionManager.modifyLiquidities` (`PositionManager.sol:172-179`) → `_executeActions` → `poolManager.unlock` (`base/BaseActionsRouter.sol:26-28`). `PoolManager.unlock` reverts `AlreadyUnlocked` if already unlocked (`v4-core/src/PoolManager.sol:105`). So the simulator cannot call `modifyLiquidities` from inside its own `unlock` callback. Confirmed.
2. **But PositionManager ships the escape hatch.** `modifyLiquiditiesWithoutUnlock(bytes actions, bytes[] params)` (`PositionManager.sol:182-188`) runs the same action router without calling `unlock`, so it works **inside** the caller's own unlock callback. Guard is `isNotLocked` (`base/ReentrancyLock.sol:10-15`): it stores `msg.sender` as the locker.
3. **Who the hook sees.**
   - PoolManager passes `msg.sender` (= **PositionManager**) as `sender` to `beforeAddLiquidity`/`beforeRemoveLiquidity`/`after*` (`v4-core/src/libraries/Hooks.sol:202,204,225,237` — `msg.sender` is the PoolManager's caller). Identical to a real deposit/withdrawal.
   - `IMsgSender(sender).msgSender()` (`v4-periphery/src/interfaces/IMsgSender.sol:12`) returns `PositionManager._getLocker()` (`PositionManager.sol:191-193`) = the `msg.sender` of the PositionManager entry call. **In a real deposit that is the user/vault; in our simulation it is the simulator contract.**
   - `params.salt = bytes32(tokenId)` (`PositionManager.sol:300,331,348,384,515`). The hook can call `PositionManager.ownerOf(tokenId)`. **MINT**: `_mint(owner, tokenId)` happens at `PositionManager.sol:369` *before* `_modifyLiquidity` (384), so `ownerOf` works in `beforeAddLiquidity`. **DECREASE_LIQUIDITY**: token still exists, `ownerOf` works. **BURN_POSITION**: `_burn(tokenId)` at `:431` happens *before* `poolManager.modifyLiquidity` (`:444`), so `ownerOf` **reverts** inside the hook on a burn-exit. A hook can therefore tell burn-exits from decrease-exits.
   - `hookData` (forwarded verbatim from the action params), `tx.origin`, `msg.value`/gas context.
4. **Direct path for comparison**: if the simulator calls `poolManager.modifyLiquidity` itself, `sender = simulator` and there is no `msgSender()` (the simulator is not a router) — a hook that distinguishes "PositionManager" from "anything else" catches it trivially. That is why PositionManager is the primary path.

**Answer:** the simulator unlocks the PoolManager itself, and inside `unlockCallback` calls `PositionManager.modifyLiquiditiesWithoutUnlock`. The hook sees `sender = PositionManager`, `msgSender() = simulator`. Where the simulator is the **vault itself** (gate-time re-simulation, V-03), `msgSender()` = the vault = what a real vault move would show: the strongest fidelity we can get on-chain.

### V-02 — clean revert + funding (answered from source)
- **Mechanism (better than `try this._simulate()`).** `simulator.simulate()` → `poolManager.unlock(data)` → `simulator.unlockCallback` → `PositionManager.modifyLiquiditiesWithoutUnlock([MINT_POSITION, DECREASE_LIQUIDITY], …)` → read PositionManager's own deltas from the PoolManager (`currencyDelta(positionManager, currency)`, the same call `DeltaResolver._getFullDebt` uses, `base/DeltaResolver.sol:60-66`) after the mint and after the decrease → **revert with the ABI-encoded report from inside the callback**. The revert unwinds the `unlock`, so `NonzeroDeltaCount != 0 → CurrencyNotSettled` (`PoolManager.sol:112`) is never reached, nothing is settled, and all state (pool liquidity, NFT mint, `nextTokenId`, transient locker, hook storage) is rolled back by the EVM. This is the V4Quoter pattern. The outer frame catches the revert with a low-level call (gas-capped, returndata copy capped) and decodes it.
- **Funding: none needed.** Add and remove happen in **one** unlock, so PositionManager's deltas net inside the PoolManager's transient accounting: we read "owed on add" (negative delta after MINT) and "credit on remove" (positive after DECREASE), then revert before any `settle`/`take`. No tokens, no Permit2, no msg.value, even for native-ETH pools. The multi-unlock variant (two `modifyLiquidities` calls from a `try this.run()` self-call) would need real funding via Permit2 (`PositionManager._pay` → `permit2.transferFrom(payer, poolManager, …)`, `PositionManager.sol:528-535`) and is **not** needed.
- **Limits to record:** (a) hooks that move real tokens in callbacks (e.g. `transferFrom(sender,…)`) see no pre-funded balance, so they would revert or behave differently; we classify as `BLOCK` (revert) or flag. (b) Hooks cannot be gas-capped individually: `Hooks.callHook` forwards all gas (`Hooks.sol:134`) and on failure copies the **entire** returndata into the wrapped error (`CustomRevert.sol:107-109`) — a returndata bomb is only bounded by capping gas of the outer `unlock` call and reading the revert data with a bounded `returndatacopy`.
- **Hook reverts come back wrapped**: `WrappedError(hook, selector, reason, details)` (`Hooks.sol:137`, `CustomRevert.sol:83-115`) — we decode the inner selector from `reason`.
- **Self-call skip**: `Hooks.noSelfCall` (`Hooks.sol:171-175`) and `afterModifyLiquidity` (`:217`) skip callbacks when the **hook itself** is `msg.sender` of PoolManager.modifyLiquidity. Not relevant to PositionManager path (sender is PositionManager), but relevant to the vault's own pool in task 7.
- **No design change required.** ARCHITECTURE §4 already states "inside `PoolManager.unlock`, modifyLiquidity (add) → modifyLiquidity (remove) → read BalanceDelta → revert". The only refinement: the add/remove are PositionManager actions via `modifyLiquiditiesWithoutUnlock`, not raw `poolManager.modifyLiquidity`.

### Fork confirmation (Task 3, 2026-11-20)
Real Unichain Sepolia PoolManager + PositionManager. Rehearsal via unlock + `modifyLiquiditiesWithoutUnlock` runs, measures, reverts, and leaves identical pool liquidity/price, ERC20 + ETH balances (simulator/hook/PoolManager), ERC6909 claims, hook storage, and PositionManager `nextTokenId` (`_snapshot` assertion on every rehearsal). Native ETH pool works with no msg.value. Fee measured 500 bps for a 500 bps hook; real round trip matches rehearsal within 1 wei. Partial V-06 data: add/remove at the same price round-trip to a 1 wei haircut; `priceMoved` flag implemented via slot0 before/after. V-08: native ETH confirmed; hookData forwarded verbatim, dependence visible by running empty vs supplied.

### V-09 — what the on-chain inspector can and can't detect (answered, Phase 2)
Evidence: `src/inspector/HookInspector.sol`, `test/unit/HookInspector.t.sol` (31 tests incl. 3 fuzz with a differential reference walk), `test/fork/HookInspectorFork.t.sol`.

**Detectable on-chain, exact:**
- Permission flags (low 14 address bits).
- DELEGATECALL (0xf4) and CALLCODE (0xf2) reachable as opcodes. The walk mirrors the EVM's JUMPDEST analysis (skip PUSH1..PUSH32 immediates). Execution can only start at 0 or at a JUMPDEST from that same walk, and decoding from any valid boundary stays aligned, so **no executable DELEGATECALL can hide from it**. Catches every delegatecall proxy (EIP-1967, transparent, UUPS, beacon proxies, EIP-1167 clones, Diamonds).
- EIP-1967 implementation/admin/beacon slot constants (and legacy zeppelinos slot) used as PUSH32 immediates.
- EIP-1167 prefix `363d3d373d3d3d363d`; EIP-7702 delegation designator (`0xef0100 || address`, 23 bytes; re-delegatable = mutable).
- `extcodehash`, code size.

**Heuristic (labelled as such):** `owner()` returning a non-zero address; ERC-165 `supportsInterface(IAccessControl)`. Probes: 30k gas each, accept exactly 32 bytes back. A hostile hook can hide (no getter, custom role names) or fake them.

**Not detectable on-chain (stated limits):**
- Another contract's storage (no opcode reads it): the EIP-1967 slot *value*, current implementation, admin.
- Mutability without delegatecall: logic that CALLs a configurable external contract, or storage-driven parameters (fees, pauses, allowlists) behind non-standard admin functions.
- Slot constants computed at runtime instead of pushed (the DELEGATECALL rule still catches the proxy).
- Metamorphic redeploy (SELFDESTRUCT + CREATE2) is dead post-Cancun (EIP-6780): code at an address can't change except via EIP-7702 delegation, which is detected.

**False positives (accepted):** DELEGATECALL in trailing metadata bytes or in a self-`Multicall` (e.g. the real PositionManager is flagged: `delegatecall = true`). Any library with external functions (delegatecall-linked) flags T3.

**Gas (measured):** first scan of real ~24 KB contracts on Unichain Sepolia: PoolManager 1.40M, PositionManager 1.52M; synthetic worst case (PUSH1-dense 24,576 bytes) 1.97M; all-single-byte-opcode code 0.23–0.24M via the word-level fast path. **Cached** (by codehash) re-inspection: ~9k (real) to ~68k (with full-length probe execution). Code above 24,576 bytes is not scanned and is T3.

### V-07 — fair share pricing without spot (answered, Phase 4)
**Method: shares are claims on liquidity units, settled in kind. No price is read anywhere.**
- Deposit of `s` shares (supply `S`): for every position add `ceil(L_i·s/S)` liquidity (PositionManager INCREASE) and pay `ceil(idle·s/S)` of each idle token. The depositor pays exactly what the PoolManager charges for that liquidity at that moment, plus the idle slice.
- Withdraw of `s`: remove `floor(L_i·s/S)` (DECREASE, the rehearsed exit path) and `floor(idle·s/S)`; the withdrawer receives what the PoolManager pays out.
- Before any share change, every position's accrued fees are swept to idle (DECREASE 0 + TAKE), so a newcomer pays for them and a leaver gets only their slice.
- Rounding always favours remaining holders (deposits round up, withdrawals down).

**Why it defeats the Arrakis-V1 / spot-manipulation class:** the vault never converts holdings to a single value with `slot0`, so there is no price to push. Moving the price before a deposit makes the attacker pay the manipulated composition for the same liquidity units; moving it before a withdrawal gives them the manipulated composition for the same units — exactly what a plain LP faces, and the manipulation swap itself loses to all liquidity in the pool. Evidence (`test/fork/LeadlineVault.t.sol`, vault is the only LP, so manipulation is as strong as it gets):
- `test_manipulation_depositAtMovedPrice_noProfit`: push price with an 8e18 swap, deposit (doubling supply), push back, withdraw → attacker ends **0.105e18 down**; honest holder's liquidity and idle per share not reduced.
- `test_manipulation_withdrawAtMovedPrice_noProfit`: attacker gets 199.883e18 vs **199.999e18 for a fair withdraw**; remaining holder's liquidity per share not reduced.
- `testFuzz_depositWithdraw_neverDilutes` (256 runs): liquidity-per-share and idle-per-share never decrease on deposit or withdraw. A mutation that rounds the idle charge down is caught by it.
- `test_fees_go_toExistingHolders_notToNewDepositor`, `test_donation_doesNotGiftNewDepositor`, `test_deposit_withdraw_roundTrip_noValueCreated`.

Rejected: TWAP/oracle (v4 has no built-in oracle; adds a manipulable or trusted dependency), deviation guards and delays (heuristic; still price-based). OZ `BaseCustomAccounting` was considered: it is single-pool and can't hold positions in other hooked pools.

### V-03 — in-transaction re-rehearsal gas (answered, Phase 4)
Feasible. Measured on the Unichain Sepolia fork (`test_enter_homePool_admitted_vaultIsT2`): one `enter` = inspector (cached scan) + rehearsal AS THE VAULT (MINT + DECREASE via `modifyLiquiditiesWithoutUnlock`, revert with report) + real MINT + settlement ≈ **3.13M gas**. The rehearsal phases are capped at `maxGasPerPhase` (2M in tests), so a hostile hook can't make `enter` cost more than ~2×cap + overhead; the call needs ~4.3M gas available or it reverts `InsufficientGas` (loud, not a false verdict). Deposits/withdrawals don't rehearse: deposit ≈ 208k, withdraw ≈ 154k gas with 2 positions.

### V-09 update (2026-11-25): reachability rule and scan cost
Compiled Solidity (esp. via_ir) appends constant data after the last terminator, and the opcode walk used to read those bytes as code: the vault's own runtime was flagged T3 because of two `0xf4` bytes in its trailing data (found at offsets 24227 and 24279, after the final `INVALID`). Fixed with a **reachability rule**: a DELEGATECALL/CALLCODE only counts if execution can reach it — from offset 0 or from a JUMPDEST, with no STOP/JUMP/RETURN/REVERT/INVALID/SELFDESTRUCT in between. This is sound (an executed instruction is reached from 0 or a jump to a JUMPDEST by straight-line flow) and still catches the evasion attempt "park a DELEGATECALL after INVALID behind a JUMPDEST" (`test_hiddenAfterInvalid_butReachableByJumpdest_stillCaught`). Differential fuzz against a plain reference walk with the same rule: `testFuzz_scanMatchesReference*`.
Cost: the first scan of real ~24 KB contracts is now **2.9M (PoolManager) / 3.1M (PositionManager) gas** (was 1.4–1.5M); cached lookups unchanged (~9k). Worst adversarial first scan measured: **7.5M** ("JUMPDEST DELEGATECALL" repeated); all-JUMPDEST 0.7M; all-STOP 6.2M. One-time per codehash.
