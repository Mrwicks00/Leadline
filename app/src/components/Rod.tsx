import { fmt } from "@/lib/chain";

/** One token's sounding: how much went in, how much came back. The hatched stretch is what the hook kept. */
export default function Rod({ symbol, went, back }: { symbol: string; went: bigint; back: bigint }) {
  const kept = went > back ? went - back : 0n;
  const pct = went === 0n ? 100 : Number((back * 10000n) / went) / 100;
  const shown = Math.max(0, Math.min(100, pct));
  return (
    <div className="rod">
      <div className="rod-head">
        <span className="rod-sym">{symbol}</span>
        <span className="rod-nums">
          <b>{fmt(went)}</b> in &nbsp;→&nbsp; <b>{fmt(back)}</b> back
        </span>
      </div>
      <div className="rod-track" role="img" aria-label={`${symbol}: ${shown.toFixed(2)} percent came back`}>
        <div className="rod-fill" style={{ width: `${shown}%` }} />
        {kept > 0n && <div className="rod-kept" style={{ left: `${shown}%`, width: `${100 - shown}%` }} />}
        <div className="rod-weight" style={{ left: `${shown}%` }} />
      </div>
      <div className="rod-scale">
        <span>0</span>
        <span>{kept > 0n ? `hook kept ${fmt(kept)}` : "nothing kept"}</span>
        <span>100%</span>
      </div>
    </div>
  );
}
