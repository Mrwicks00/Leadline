"use client";
import { useCallback, useEffect, useRef, useState } from "react";
import { D, EXPLORER, NoHook, PRESETS, TIERS, VERDICTS, demoKey, short, sound, type Sounding } from "@/lib/chain";
import Rod from "./Rod";
import Stamp from "./Stamp";

const ADDR = /^0x[0-9a-fA-F]{40}$/;

function sentence(s: Sounding): string {
  const kept = s.haircutBps / 100;
  switch (s.overall) {
    case "PASS":
      return kept > 0 ? `Everything that goes in comes back, give or take ${kept.toFixed(2)}%.` : "Everything that goes in comes back.";
    case "BLOCK_FEE":
      return `Put 100 in, get ${(100 - kept).toFixed(2)} out. The hook takes the rest, and the vault will not go in.`;
    case "BLOCK_LOCK":
      return "The withdrawal reverts. Anything deposited here could not be taken out again.";
    case "BLOCK_ADD":
      return "The deposit reverts, so there is nothing to withdraw. This pool needs setup we cannot do for it.";
    case "BLOCK_FAILED":
      return "The hook used up its gas allowance, which we treat as a block.";
    default:
      return "The exits work today, but this code can be changed after money is in, so the vault treats it as unsafe by default.";
  }
}

export default function Sounder() {
  const [preset, setPreset] = useState(PRESETS[0]!.id);
  const [custom, setCustom] = useState("");
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState("");
  const [res, setRes] = useState<Sounding | null>(null);
  const [label, setLabel] = useState(PRESETS[0]!.name);
  const first = useRef(true);

  const run = useCallback(async (hook: `0x${string}`, name: string) => {
    setBusy(true);
    setErr("");
    try {
      setRes(await sound(demoKey(hook)));
      setLabel(name);
    } catch (e) {
      if (e instanceof NoHook) {
        setErr(e.message);
        return;
      }
      const m = (e as Error).message.split("\n")[0] ?? "";
      setErr(
        /gas|limit|timeout|429|rate/i.test(m)
          ? "The RPC refused a call this heavy. Wait a few seconds and try again."
          : `The sounding failed: ${m.slice(0, 140)}`,
      );
    } finally {
      setBusy(false);
    }
  }, []);

  useEffect(() => {
    if (first.current) {
      first.current = false;
      void run(PRESETS[0]!.hook, PRESETS[0]!.name);
    }
  }, [run]);

  const pick = (id: string) => {
    setPreset(id);
    setCustom("");
    const p = PRESETS.find((x) => x.id === id)!;
    void run(p.hook, p.name);
  };
  const submit = (e: React.FormEvent) => {
    e.preventDefault();
    if (!ADDR.test(custom.trim())) {
      setErr("That is not a hook address: it should be 0x followed by 40 hex characters.");
      return;
    }
    setPreset("");
    void run(custom.trim() as `0x${string}`, short(custom.trim()));
  };

  return (
    <>
      <form className="console hero-tool" onSubmit={submit} aria-busy={busy}>
        <h2 className="console-title">Take a sounding</h2>
        <p className="console-lede">Pick a live demo pool, or paste any hook address. It is rehearsed on Unichain Sepolia against the demo tokens, as a read-only call.</p>
        <div className="pills" role="group" aria-label="Demo pools">
          {PRESETS.map((p) => (
            <button type="button" key={p.id} className={`pill ${preset === p.id ? "on" : ""}`} onClick={() => pick(p.id)} disabled={busy}>
              <span className="pill-name">{p.name}</span>
              <span className="pill-blurb">{p.blurb}</span>
            </button>
          ))}
        </div>
        <label className="field">
          <span>Hook address</span>
          <input value={custom} onChange={(e) => setCustom(e.target.value)} placeholder="0x…" spellCheck={false} inputMode="text" aria-describedby="hint" />
        </label>
        <div className="console-row">
          <button className="go" type="submit" disabled={busy || custom.trim() === ""}>
            {busy ? "Sounding…" : "Sound this hook"}
          </button>
          <span id="hint" className="hint">
            {busy ? "Adding liquidity, removing it, then undoing both." : "Nothing is sent and nothing is spent."}
          </span>
        </div>
        {err && <p className="err" role="alert">{err}</p>}
      </form>

      <section id="sounding" className="sounding" aria-live="polite">
        {!res && !err && <p className="empty">Sounding the plain hook…</p>}
        {res && (
          <div className={`result ${busy ? "stale" : ""}`}>
            <header className="result-head">
              <p className="eyebrow">Sounding · {label}</p>
              <p className="result-line">{sentence(res)}</p>
            </header>
            <div className="result-grid">
              <Stamp s={res} />
              <div className="rods">
                <Rod symbol="LLA" went={res.decrease.added0} back={res.decrease.returned0} />
                <Rod symbol="LLB" went={res.decrease.added1} back={res.decrease.returned1} />
              </div>
              <dl className="facts">
                <div><dt>Verdict, decrease exit</dt><dd className={`v v-${res.decrease.verdict}`}>{VERDICTS[res.decrease.verdict]}</dd></div>
                <div><dt>Verdict, burn exit</dt><dd className={`v v-${res.burn.verdict}`}>{VERDICTS[res.burn.verdict]}</dd></div>
                <div><dt>Code tier</dt><dd>{TIERS[res.tier]}{res.upgradeable ? " · upgradeable" : res.delegatecall ? " · delegatecall" : res.returnDelta ? " · return-delta" : ""}</dd></div>
                <div><dt>Worst haircut</dt><dd>{(res.haircutBps / 100).toFixed(2)}%</dd></div>
                <div><dt>Gas, add / remove</dt><dd>{res.decrease.gasUsedAdd.toLocaleString()} / {res.decrease.gasUsedRemove.toLocaleString()}</dd></div>
                <div><dt>Sounded at block</dt><dd>{res.block.toString()}</dd></div>
              </dl>
            </div>
            <p className="result-foot">
              Hook <a href={`${EXPLORER}/address/${res.key.hooks}`} target="_blank" rel="noreferrer">{short(res.key.hooks, 6)}</a> · pool <span className="mono">{short(res.poolId, 6)}</span> · tokens {short(D.tokenA!)} / {short(D.tokenB!)}
            </p>
          </div>
        )}
      </section>
    </>
  );
}
