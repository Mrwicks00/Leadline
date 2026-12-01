import { readFileSync } from "node:fs";
import { viemChain } from "./chain.js";
import { runTick } from "./tick.js";
import type { Config } from "./types.js";

// Usage: tsx src/index.ts [--once] [--dry-run] [--config path]
// Env:   RPC_URL (or UNICHAIN_SEPOLIA_RPC), CURATOR_PRIVATE_KEY (or PRIVATE_KEY). Never commit keys.
const argv = process.argv.slice(2);
const flag = (n: string) => argv.includes(n);
const cfgPath = argv.includes("--config") ? argv[argv.indexOf("--config") + 1]! : "config.json";
const cfg: Config = JSON.parse(readFileSync(cfgPath, "utf8"));
const rpc = process.env.RPC_URL ?? process.env.UNICHAIN_SEPOLIA_RPC;
const rawKey = process.env.CURATOR_PRIVATE_KEY ?? process.env.PRIVATE_KEY;
const pk = (rawKey && !rawKey.startsWith("0x") ? `0x${rawKey}` : rawKey) as `0x${string}` | undefined;
if (!rpc) throw new Error("set RPC_URL (anvil fork or Unichain Sepolia)");
if (!pk) throw new Error("set CURATOR_PRIVATE_KEY (the vault's curator key)");

const chain = viemChain(rpc, pk, cfg);
const log = (l: string) => console.log(`${new Date().toISOString()}  ${l}`);
log(`curator ${chain.account.address} | vault ${cfg.vault} | registry ${cfg.registry} | ${cfg.targets.length} target(s)`);

const once = flag("--once");
const dryRun = flag("--dry-run");
for (;;) {
  try {
    await runTick(chain, cfg, { dryRun }, log);
  } catch (e) {
    log(`tick failed: ${(e as Error).message.split("\n")[0]}`);
  }
  if (once) break;
  await new Promise((r) => setTimeout(r, cfg.intervalMs));
}
