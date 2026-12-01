"use client";
import { useEffect, useState } from "react";
import { D, EXPLORER, PRESETS, demoKey, fmt, poolIdOf, readBook, short, type Book } from "@/lib/chain";

const names = new Map<string, string>(PRESETS.map((p) => [poolIdOf(demoKey(p.hook)), p.name]));

export default function BookView() {
  const [b, setB] = useState<Book | null>(null);
  const [err, setErr] = useState("");
  useEffect(() => {
    readBook().then(setB).catch(() => setErr("Could not read the vault from the RPC. Refresh to try again."));
  }, []);
  if (err) return <p className="err">{err}</p>;
  if (!b) return <p className="empty">Reading the vault…</p>;
  const total0 = b.idle0 + b.positions.reduce((a, p) => a + p.book0, 0n);
  const total1 = b.idle1 + b.positions.reduce((a, p) => a + p.book1, 0n);
  return (
    <div className="book">
      <dl className="book-totals">
        <div><dt>Shares outstanding</dt><dd>{fmt(b.supply, 2)}</dd></div>
        <div><dt>Idle LLA / LLB</dt><dd>{fmt(b.idle0, 2)} / {fmt(b.idle1, 2)}</dd></div>
        <div><dt>At cost, all in</dt><dd>{fmt(total0, 2)} / {fmt(total1, 2)}</dd></div>
        <div><dt>Positions</dt><dd>{b.positions.length}</dd></div>
      </dl>
      {b.positions.length === 0 ? (
        <p className="empty">No positions yet. The curator bot enters pools the registry and the vault both accept.</p>
      ) : (
        <div className="table-wrap">
          <table>
            <thead>
              <tr><th>Pool</th><th>Cost in</th><th>Liquidity</th><th>Last probed</th><th>Status</th></tr>
            </thead>
            <tbody>
              {b.positions.map((p) => {
                const age = b.block - p.lastProbe;
                const stale = age > b.probeMaxAge;
                return (
                  <tr key={p.index}>
                    <td><b>{names.get(p.poolId) ?? "Other pool"}</b><span className="sub mono">{short(p.poolId, 5)}</span></td>
                    <td className="mono">{fmt(p.book0, 2)} / {fmt(p.book1, 2)}</td>
                    <td className="mono">{p.liquidity.toString().replace(/\B(?=(\d{3})+(?!\d))/g, " ")}</td>
                    <td>{age.toString()} blocks ago{stale ? <span className="sub warn">overdue: deposits paused</span> : null}</td>
                    <td><span className={`tag ${p.quarantined ? "tag-reef" : "tag-clear"}`}>{p.quarantined ? "Quarantined" : "Clear"}</span></td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
      <p className="result-foot">
        Vault <a href={`${EXPLORER}/address/${D.LeadlineVaultHook}`} target="_blank" rel="noreferrer">{short(D.LeadlineVaultHook!, 6)}</a> · read at block {b.block.toString()} · a position must be probed within {b.probeMaxAge.toString()} blocks or the vault stops taking new deposits.
      </p>
    </div>
  );
}
