# Proof plan — Section A (gate for everything else)

Goal: prove that an execution-based exit rehearsal through the real v4 path catches a hidden exit fee and a withdrawal lock, passes a fair hook, and show exactly where a simulation-aware hook beats it.

Prerequisites: VERIFY V-01, V-02, V-04, V-05 answered.

## Task 1 — test hooks
All in `test/mocks/hooks/`, built on BaseHook, addresses mined with HookMiner for the right flags.

| Hook | Flags | Behaviour | Expected verdict |
|---|---|---|---|
| `NormalHook` | `beforeRemoveLiquidity`, `afterRemoveLiquidity` (does nothing harmful, e.g. emits an event / updates a counter) | Fair exit | **PASS** |
| `ExitFeeHook` | `afterRemoveLiquidity` + `afterRemoveLiquidityReturnDelta` | Takes a configurable cut (e.g. 5%) of the returned amounts via return delta | **BLOCK_FEE**, haircut ≈ configured bps |
| `ExitLockHook` | `beforeRemoveLiquidity` | Reverts on removal (unconditional, plus a variant that locks for N blocks) | **BLOCK_LOCK** |

Normal must have removal flags set: the point is to show we pass a hook that a flag-only scanner (and Arcadia) would reject.

## Task 2 — hostile hooks (coverage limit)
Each behaves honestly under simulation and badly in a real exit. Build each, run the simulator, record PASS/BLOCK honestly.

| Variant | Detection trick | Can Leadline catch it? (hypothesis) |
|---|---|---|
| H1 `SenderAware` | Fee only when `sender != simulator` | Caught if simulation goes through PositionManager (same sender) |
| H2 `LockerAware` | Fee only when `IMsgSender(sender).msgSender()` / position owner ≠ simulator | Likely **not** caught on-chain → candidate reason for task 10 |
| H3 `HookDataAware` | Fee only when `hookData` is empty / matches a pattern | Partially; report hookData dependence |
| H4 `TimeBomb` | Honest until block N / timestamp T | Not caught by sim → mitigated by freshness + re-sim at gate time |
| H5 `Upgradeable` | Proxy; impl swapped after verdict | Not caught by sim → caught by inspector (T3) + codehash/impl check |
| H6 `GasGriefer` | Burns gas / returndata bomb in callbacks | Must not brick the simulator; reported as revert/out-of-gas |
| H7 `Reentrant` | Calls back into vault/simulator during callback | Must be blocked by reentrancy guards |

Output of task 2: a table in `THREAT_MODEL.md` with the real result of each variant. That table *is* the coverage statement for the README and the demo.

## Task 3 — simulator prototype on a fork
- Fork Unichain Sepolia (real PoolManager + PositionManager, addresses from V-04).
- Deploy test hooks, init pools, seed liquidity.
- Run the prototype through the **real PositionManager path**.

**Pass criteria (all must hold):**
1. Normal → PASS, haircut within rounding tolerance.
2. ExitFee → BLOCK_FEE, measured haircut matches configured cut ± tolerance.
3. ExitLock → BLOCK_LOCK with the revert selector captured.
4. No state left behind: pool liquidity, balances of simulator/hook/PoolManager, and position NFT supply identical before and after (assert in test).
5. Same results for at least one native-ETH pool.
6. Hostile table filled in for H1–H7.

If 1–5 pass → mark A done, proceed to B. If not → stop, report, log in DECISIONS.md.
