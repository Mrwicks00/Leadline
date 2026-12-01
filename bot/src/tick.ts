import { REGISTRY_VERDICT, REHEARSAL_VERDICT, TIER } from "./abi.js";
import type { Chain, Config, Logger, Target } from "./types.js";

export interface TickOptions {
  dryRun: boolean;
}

export interface TickResult {
  recorded: string[];
  entered: string[];
  refused: { target: string; reason: string }[];
  probed: number[];
  exited: number[];
}

/** Pretty-print a decoded vault revert, e.g. "ExitUnsafe(BLOCK_FEE)". */
export function describeRevert(name: string, args: readonly unknown[]): string {
  if (name === "ExitUnsafe") return `ExitUnsafe(${REHEARSAL_VERDICT[Number(args[0])] ?? args[0]})`;
  if (name === "TierNotAdmitted") return `TierNotAdmitted(${TIER[Number(args[0])] ?? args[0]})`;
  return args.length ? `${name}(${args.map(String).join(", ")})` : name;
}

/**
 * One pass of the curator. Order matters and mirrors the vault's own rules:
 *   1. keep the public verdict fresh (anyone may record; the bot does it for the targets),
 *   2. only try to enter a target whose verdict is PASS and whose pool the owner approved,
 *   3. ask the vault first with an eth_call: its answer (not the bot's) decides, and a refusal is logged by name,
 *   4. probe aged positions (permissionless) and optionally exit quarantined ones.
 * The bot never overrides the vault: it can only ask it.
 */
export async function runTick(chain: Chain, cfg: Config, opts: TickOptions, log: Logger): Promise<TickResult> {
  const res: TickResult = { recorded: [], entered: [], refused: [], probed: [], exited: [] };
  const block = await chain.blockNumber();
  log(`tick @ block ${block}${opts.dryRun ? " (dry run: no transactions)" : ""}`);

  const held = await chain.positions();
  for (const t of cfg.targets) {
    const id = chain.poolId(t.key);
    let { verdict, rec } = await chain.latest(id);
    if (verdict === 0) {
      log(`[${t.name}] verdict UNVERIFIED (never recorded or stale) -> rehearsing now`);
      if (opts.dryRun) {
        log(`[${t.name}] dry run: would call registry.recordCanonical`);
        continue;
      }
      try {
        const { hash, block: recBlock } = await chain.recordCanonical(t.key);
        res.recorded.push(t.name);
        log(`[${t.name}] recorded (tx ${hash})`);
        ({ verdict, rec } = await chain.latest(id, recBlock)); // read AT the recording block: a load-balanced RPC node may lag
      } catch (e) {
        res.refused.push({ target: t.name, reason: `record failed: ${(e as Error).message.split("\n")[0]}` });
        log(`[${t.name}] record failed: ${(e as Error).message.split("\n")[0]}`);
        continue;
      }
    }
    log(
      `[${t.name}] registry: ${REGISTRY_VERDICT[verdict]} | tier ${TIER[rec.tier]} | worst haircut ${rec.haircutBps} bps` +
        ` | exits: decrease ${REHEARSAL_VERDICT[rec.decreaseVerdict]}, burn ${REHEARSAL_VERDICT[rec.burnVerdict]}` +
        ` | recorded at block ${rec.blockNumber}`,
    );
    if (verdict !== 1) {
      const why = `registry says ${REGISTRY_VERDICT[verdict]}: not entering`;
      res.refused.push({ target: t.name, reason: why });
      log(`[${t.name}] SKIP: ${why}`);
      continue;
    }
    if (!(await chain.approvedPool(id))) {
      const why = "pool is not on the owner's allowlist (vault.approvedPool)";
      res.refused.push({ target: t.name, reason: why });
      log(`[${t.name}] SKIP: ${why}`);
      continue;
    }
    if (held.some((p) => p.poolId === id && p.liquidity > 0n)) {
      log(`[${t.name}] already holds a position in this pool: not entering again`);
      continue;
    }
    const revert = await chain.simulateEnter(t);
    if (revert) {
      const why = `vault refuses: ${describeRevert(revert.name, revert.args)}`;
      res.refused.push({ target: t.name, reason: why });
      log(`[${t.name}] REFUSED by the vault's own gate: ${why}`);
      continue;
    }
    if (opts.dryRun) {
      log(`[${t.name}] dry run: the vault would accept the entry`);
      continue;
    }
    const { hash } = await chain.enter(t);
    res.entered.push(t.name);
    log(`[${t.name}] ENTERED (tx ${hash})`);
  }

  // positions: probe the aged ones, exit the quarantined ones
  const maxAge = await chain.probeMaxAge();
  const due = BigInt(Math.floor(Number(maxAge) * cfg.probeAtFraction));
  for (const p of await chain.positions()) {
    if (p.liquidity === 0n) continue;
    const age = block - p.lastProbeBlock;
    if (p.quarantined) {
      log(`position #${p.index} is QUARANTINED (its exit failed a probe)`);
      if (cfg.autoExitQuarantined && !opts.dryRun) {
        try {
          const { hash } = await chain.exit(p.index);
          res.exited.push(p.index);
          log(`position #${p.index} exited (tx ${hash})`);
        } catch (e) {
          log(`position #${p.index} exit failed: ${(e as Error).message.split("\n")[0]}`);
        }
        continue;
      }
    }
    if (age >= due) {
      log(`position #${p.index} last probed ${age} blocks ago (due at ${due}) -> probing`);
      if (opts.dryRun) continue;
      try {
        const { hash, verdict } = await chain.probe(p.index);
        res.probed.push(p.index);
        log(`position #${p.index} probed (tx ${hash})${verdict === undefined ? "" : ` -> ${REHEARSAL_VERDICT[verdict]}`}`);
      } catch (e) {
        log(`position #${p.index} probe failed: ${(e as Error).message.split("\n")[0]}`);
      }
    }
  }
  return res;
}

export function targetByName(cfg: Config, name: string): Target | undefined {
  return cfg.targets.find((t) => t.name === name);
}
