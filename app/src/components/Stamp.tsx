import type { Sounding } from "@/lib/chain";

const COPY: Record<Sounding["overall"], { title: string; sub: (s: Sounding) => string; tone: "clear" | "shoal" | "reef" }> = {
  PASS: { title: "Clear to enter", sub: () => "Deposit, both exits and the code scan all pass", tone: "clear" },
  BLOCK_FEE: { title: "Shoal", sub: (s) => `The hook keeps ${(s.haircutBps / 100).toFixed(2)}% of every exit`, tone: "shoal" },
  BLOCK_LOCK: { title: "Reef", sub: () => "Withdrawals revert: money would be stuck", tone: "reef" },
  BLOCK_ADD: { title: "Closed", sub: () => "The deposit itself reverts on this pool", tone: "reef" },
  BLOCK_FAILED: { title: "Unsoundable", sub: () => "The hook burned its gas allowance", tone: "reef" },
  BLOCK_RISK: { title: "Uncharted", sub: (s) => `Rehearsal passes, but the code is ${s.upgradeable ? "upgradeable" : "high-risk"} (tier T${s.tier})`, tone: "shoal" },
};

export default function Stamp({ s }: { s: Sounding }) {
  const c = COPY[s.overall];
  return (
    <div className={`stamp stamp-${c.tone}`} role="status">
      <div className="stamp-title">{c.title}</div>
      <div className="stamp-code">{s.overall.replace("_", " ")}</div>
      <p>{c.sub(s)}</p>
    </div>
  );
}
