import { describe, expect, it } from "vitest";
import { describeRevert, runTick } from "../src/tick.js";
import type { Chain, Config, PositionView, StoredVerdict, Target } from "../src/types.js";

const key = {
  currency0: "0x0000000000000000000000000000000000000001",
  currency1: "0x0000000000000000000000000000000000000002",
  fee: 3000,
  tickSpacing: 60,
  hooks: "0x0000000000000000000000000000000000000003",
} as const;
const target: Target = { name: "pool-A", key, tickLower: -1200, tickUpper: 1200, liquidity: "1000000000000000000" };
const cfg: Config = { vault: "0x01", registry: "0x02", targets: [target], intervalMs: 1000, probeAtFraction: 0.5, autoExitQuarantined: true } as unknown as Config;

const rec = (over: Partial<StoredVerdict> = {}): StoredVerdict => ({
  verdict: 1, tier: 1, decreaseVerdict: 0, burnVerdict: 0, haircutBps: 0, blockNumber: 100n, timestamp: 0n,
  upgradeable: false, hook: key.hooks, hookCodeHash: "0x00", ...over,
});

function mock(o: {
  verdict?: number[]; // successive answers of latest()
  rec?: StoredVerdict;
  approved?: boolean;
  enterRevert?: { name: string; args: unknown[] } | null;
  positions?: PositionView[];
  block?: bigint;
}) {
  const calls: string[] = [];
  const answers = [...(o.verdict ?? [1])];
  const chain: Chain = {
    blockNumber: async () => o.block ?? 1000n,
    poolId: () => "0xabc",
    latest: async () => ({ verdict: answers.length > 1 ? answers.shift()! : answers[0]!, rec: o.rec ?? rec() }),
    recordCanonical: async () => (calls.push("record"), { hash: "0xr" }),
    approvedPool: async () => o.approved ?? true,
    probeMaxAge: async () => 300n,
    positions: async () => o.positions ?? [],
    simulateEnter: async () => o.enterRevert ?? null,
    enter: async () => (calls.push("enter"), { hash: "0xe" }),
    probe: async (i) => (calls.push(`probe${i}`), { hash: "0xp", verdict: 0 }),
    exit: async (i) => (calls.push(`exit${i}`), { hash: "0xx" }),
  };
  return { chain, calls };
}
const run = (m: ReturnType<typeof mock>, dryRun = false) => {
  const lines: string[] = [];
  return runTick(m.chain, cfg, { dryRun }, (l) => lines.push(l)).then((r) => ({ r, lines }));
};

describe("runTick", () => {
  it("PASS + approved + vault accepts -> enters", async () => {
    const m = mock({});
    const { r } = await run(m);
    expect(r.entered).toEqual(["pool-A"]);
    expect(m.calls).toEqual(["enter"]);
  });

  it("does not enter a pool it already holds", async () => {
    const m = mock({ positions: [{ index: 0, poolId: "0xabc", tokenId: 1n, liquidity: 5n, lastProbeBlock: 999n, quarantined: false, earmarked: 0n }] });
    const { r, lines } = await run(m);
    expect(m.calls).toEqual([]);
    expect(r.entered).toEqual([]);
    expect(lines.join("\n")).toContain("already holds");
  });

  it("records first when the verdict is UNVERIFIED, then enters if it passes", async () => {
    const m = mock({ verdict: [0, 1] });
    const { r } = await run(m);
    expect(m.calls).toEqual(["record", "enter"]);
    expect(r.recorded).toEqual(["pool-A"]);
  });

  it("never enters a blocked pool, and says why", async () => {
    for (const v of [2, 3, 4, 5, 6]) {
      const m = mock({ verdict: [v] });
      const { r, lines } = await run(m);
      expect(m.calls).toEqual([]);
      expect(r.refused[0]!.reason).toContain("registry says BLOCK");
      expect(lines.join("\n")).toContain("SKIP");
    }
  });

  it("does not try a pool the owner has not approved", async () => {
    const m = mock({ approved: false });
    const { r } = await run(m);
    expect(m.calls).toEqual([]);
    expect(r.refused[0]!.reason).toContain("allowlist");
  });

  it("the vault's own refusal wins and is logged by name", async () => {
    const m = mock({ enterRevert: { name: "ExitUnsafe", args: [1] } });
    const { r, lines } = await run(m);
    expect(m.calls).toEqual([]);
    expect(r.refused[0]!.reason).toBe("vault refuses: ExitUnsafe(BLOCK_FEE)");
    expect(lines.join("\n")).toContain("REFUSED by the vault's own gate");
  });

  it("dry run sends nothing", async () => {
    const m = mock({ verdict: [0], positions: [{ index: 0, poolId: "0xabc", tokenId: 1n, liquidity: 5n, lastProbeBlock: 0n, quarantined: true, earmarked: 0n }] });
    await run(m, true);
    expect(m.calls).toEqual([]);
    const m2 = mock({});
    await run(m2, true);
    expect(m2.calls).toEqual([]);
  });

  it("probes a position whose last probe is older than half of probeMaxAge", async () => {
    const m = mock({ block: 1000n, positions: [
      { index: 0, poolId: "0xabc", tokenId: 1n, liquidity: 5n, lastProbeBlock: 800n, quarantined: false, earmarked: 0n }, // 200 >= 150 -> probe
      { index: 1, poolId: "0xabc", tokenId: 2n, liquidity: 5n, lastProbeBlock: 950n, quarantined: false, earmarked: 0n }, // 50 < 150 -> skip
    ] });
    const { r } = await run(m);
    expect(r.probed).toEqual([0]);
  });

  it("exits a quarantined position (and skips empty ones)", async () => {
    const m = mock({ positions: [
      { index: 0, poolId: "0xabc", tokenId: 1n, liquidity: 5n, lastProbeBlock: 999n, quarantined: true, earmarked: 0n },
      { index: 1, poolId: "0xabc", tokenId: 2n, liquidity: 0n, lastProbeBlock: 0n, quarantined: true, earmarked: 0n },
    ] });
    const { r } = await run(m);
    expect(r.exited).toEqual([0]);
    expect(m.calls).toContain("exit0");
    expect(m.calls).not.toContain("exit1");
  });

  it("describes reverts readably", () => {
    expect(describeRevert("TierNotAdmitted", [3])).toBe("TierNotAdmitted(T3)");
    expect(describeRevert("CapExceeded", [0n])).toBe("CapExceeded(0)");
    expect(describeRevert("NotCurator", [])).toBe("NotCurator");
  });
});
