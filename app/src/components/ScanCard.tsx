import { CHAINS, TIERS, short, type Scan } from "@/lib/chain";

const TIER_COPY = [
  { title: "No exit callbacks", tone: "clear", line: "This hook cannot touch liquidity adds or removals, so it cannot take a cut or block an exit." },
  { title: "Callbacks only", tone: "clear", line: "It runs code on adds or removals, but nothing in its bytecode points to a cut, an admin or an upgrade." },
  { title: "Can take a cut or has an admin", tone: "shoal", line: "It can return a delta on removals, or it has an owner. A rehearsal is needed to see what an exit actually pays." },
  { title: "Upgradeable or delegating", tone: "reef", line: "Its code can be swapped or runs someone else's code. The vault blocks this tier by default." },
] as const;

export default function ScanCard({ s, stale }: { s: Scan; stale?: boolean }) {
  const c = TIER_COPY[s.tier]!;
  const ex = CHAINS[s.chain].explorer;
  const signs = [s.proxy && "proxy pattern", s.delegatecall && "delegatecall", s.returnDelta && "return-delta flag", s.hasOwner && "owner()"].filter(Boolean) as string[];
  return (
    <div className={`result ${stale ? "stale" : ""}`}>
      <header className="result-head">
        <p className="eyebrow">Code scan · {CHAINS[s.chain].label}</p>
        <p className="result-line">{s.name ?? "Not in the Uniswap hooklist"}</p>
        {s.blurb && <p className="scan-blurb">{s.blurb}</p>}
      </header>
      {s.noCode ? (
        <p className="err">There is no contract at this address on {CHAINS[s.chain].label}.</p>
      ) : (
        <div className="result-grid">
          <div className={`stamp stamp-${c.tone}`} role="status">
            <div className="stamp-title">{TIERS[s.tier]}</div>
            <div className="stamp-code">{c.title}</div>
            <p>{c.line}</p>
          </div>
          <div className="rods">
            <div>
              <p className="scan-h">Warning signs in the code</p>
              <p className="scan-p">{signs.length ? signs.join(", ") : "none found"}</p>
            </div>
            <div>
              <p className="scan-h">Callbacks it uses ({s.flags.length})</p>
              <p className="scan-flags">{s.flags.length ? s.flags.join("  ·  ") : "none"}</p>
            </div>
          </div>
          <dl className="facts">
            <div><dt>Tier</dt><dd>{TIERS[s.tier]}</dd></div>
            <div><dt>Our scan flags it as upgradeable</dt><dd>{s.upgradeable ? "yes" : "no signs"}</dd></div>
            <div><dt>Hooklist says upgradeable</dt><dd>{s.listedUpgradeable === undefined ? "not listed" : s.listedUpgradeable ? "yes" : "no"}</dd></div>
            <div><dt>Code size</dt><dd>{s.codeSize.toString()} bytes</dd></div>
          </dl>
        </div>
      )}
      {s.upgradeable && s.listedUpgradeable === false && (
        <p className="scan-note">The hooklist says this hook is not upgradeable. Our scan flags it because its code can delegatecall. That is a known over-caution: a vault owner can choose to accept hooks whose only warning sign is a plain delegatecall.</p>
      )}
      <p className="result-foot">
        Hook <a href={`${ex}/address/${s.hook}`} target="_blank" rel="noreferrer">{short(s.hook, 6)}</a> · this is a read of the hook's bytecode. It does not run a deposit and withdrawal; that needs the hook's pool and Leadline's contracts on {CHAINS[s.chain].label}.
      </p>
    </div>
  );
}
