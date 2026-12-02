"use client";
import { useCallback, useEffect, useRef, useState } from "react";
import {
  CHAINS, D, EXPLORER, NoHook, PRESETS, REAL_EXAMPLES, TIERS, VERDICTS, demoKey, scan, short, sound,
  type ChainId, type Scan, type Sounding,
} from "@/lib/chain";
import Rod from "./Rod";
import Stamp from "./Stamp";
import ScanCard from "./ScanCard";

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

const hookName = (a: string) => PRESETS.find((p) => p.hook.toLowerCase() === a.toLowerCase())?.name;

export default function Sounder() {
  const [chain, setChain] = useState<ChainId>("sepolia");
  const scanning = CHAINS[chain].mode === "scan";
  const [preset, setPreset] = useState(PRESETS[0]!.id);
  const [custom, setCustom] = useState("");
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState("");
  const [res, setRes] = useState<Sounding | null>(null);
  const [scanRes, setScanRes] = useState<Scan | null>(null);
  const [label, setLabel] = useState(PRESETS[0]!.name);
  const first = useRef(true);

  const fail = (e: unknown) => {
    if (e instanceof NoHook) return setErr(e.message);
    const m = (e as Error).message.split("\n")[0] ?? "";
    setErr(
      /gas|limit|timeout|429|rate/i.test(m)
        ? "The RPC refused a call this heavy. Wait a few seconds and try again."
        : `That did not work: ${m.slice(0, 140)}`,
    );
  };

  const runRehearse = useCallback(async (hook: `0x${string}`, name: string) => {
    setBusy(true);
    setErr("");
    try {
      setRes(await sound(demoKey(hook)));
      setScanRes(null);
      setLabel(name);
    } catch (e) {
      fail(e);
    } finally {
      setBusy(false);
    }
  }, []);

  const runScan = useCallback(async (c: "unichain" | "ethereum", hook: `0x${string}`) => {
    setBusy(true);
    setErr("");
    try {
      setScanRes(await scan(c, hook));
    } catch (e) {
      fail(e);
    } finally {
      setBusy(false);
    }
  }, []);

  useEffect(() => {
    if (!first.current) return;
    first.current = false;
    // a link like /?net=unichain&hook=0x… opens straight on a scan (handy for a demo)
    const q = new URLSearchParams(window.location.search);
    const net = q.get("net");
    if (net === "unichain" || net === "ethereum") {
      const hook = (q.get("hook") ?? REAL_EXAMPLES[net][0]!.hook) as `0x${string}`;
      setChain(net);
      setPreset(hook);
      void runScan(net, hook);
    } else {
      void runRehearse(PRESETS[0]!.hook, PRESETS[0]!.name);
    }
  }, [runRehearse, runScan]);

  const switchChain = (c: ChainId) => {
    if (busy || c === chain) return;
    setChain(c);
    setErr("");
    setCustom("");
    setPreset("");
    if (c === "sepolia") {
      setScanRes(null);
      setPreset(PRESETS[0]!.id);
      void runRehearse(PRESETS[0]!.hook, PRESETS[0]!.name);
    } else {
      setRes(null);
      const first = REAL_EXAMPLES[c][0]!;
      setPreset(first.hook);
      void runScan(c, first.hook);
    }
  };
  const pickDemo = (id: string) => {
    setPreset(id);
    setCustom("");
    const p = PRESETS.find((x) => x.id === id)!;
    void runRehearse(p.hook, p.name);
  };
  const pickReal = (hook: `0x${string}`) => {
    if (!scanning) return;
    setPreset(hook);
    setCustom("");
    void runScan(chain as "unichain" | "ethereum", hook);
  };
  const submit = (e: React.FormEvent) => {
    e.preventDefault();
    const a = custom.trim();
    if (!ADDR.test(a)) {
      setErr("That is not a hook address: it should be 0x followed by 40 hex characters.");
      return;
    }
    setPreset("");
    if (scanning) void runScan(chain as "unichain" | "ethereum", a as `0x${string}`);
    else void runRehearse(a as `0x${string}`, hookName(a) ?? short(a));
  };

  return (
    <>
      <form className="console hero-tool" onSubmit={submit} aria-busy={busy}>
        <h2 className="console-title">{scanning ? "Scan a real hook" : "Take a sounding"}</h2>
        <div className="tabs" role="tablist" aria-label="Network">
          {(Object.keys(CHAINS) as ChainId[]).map((c) => (
            <button type="button" role="tab" aria-selected={chain === c} key={c} className={`tab ${chain === c ? "on" : ""}`} onClick={() => switchChain(c)} disabled={busy}>
              {CHAINS[c].label}
            </button>
          ))}
        </div>
        <p className="console-lede">
          {scanning
            ? `Reads a hook's code on ${CHAINS[chain].label} and tiers it, with its name from the Uniswap hooklist. A full rehearsal needs a pool and our contracts on that chain, so on this network it is a code scan only.`
            : "Pick a live demo pool, or paste a hook address. It is rehearsed on Unichain Sepolia against the demo tokens, as a read-only call."}
        </p>
        <div className="pills" role="group" aria-label={scanning ? "Real hooks" : "Demo pools"}>
          {scanning
            ? REAL_EXAMPLES[chain as "unichain" | "ethereum"].map((p) => (
                <button type="button" key={p.hook} className={`pill ${preset === p.hook ? "on" : ""}`} onClick={() => pickReal(p.hook)} disabled={busy}>
                  <span className="pill-name">{p.name}</span>
                  <span className="pill-blurb">{p.why}</span>
                </button>
              ))
            : PRESETS.map((p) => (
                <button type="button" key={p.id} className={`pill ${preset === p.id ? "on" : ""}`} onClick={() => pickDemo(p.id)} disabled={busy}>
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
            {busy ? (scanning ? "Scanning…" : "Sounding…") : scanning ? "Scan this hook" : "Sound this hook"}
          </button>
          <span id="hint" className="hint">
            {busy ? (scanning ? "Reading the hook's code." : "Adding liquidity, removing it, then undoing both.") : "Nothing is sent and nothing is spent."}
          </span>
        </div>
        {err && <p className="err" role="alert">{err}</p>}
      </form>

      <section id="sounding" className="sounding" aria-live="polite">
        {!res && !scanRes && !err && <p className="empty">Working…</p>}
        {scanning && scanRes && <ScanCard s={scanRes} stale={busy} />}
        {!scanning && res && (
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
              Hook <b>{hookName(res.key.hooks) ?? "unnamed"}</b> <a href={`${EXPLORER}/address/${res.key.hooks}`} target="_blank" rel="noreferrer">{short(res.key.hooks, 6)}</a> · pool <span className="mono">{short(res.poolId, 6)}</span> · tokens {short(D.tokenA!)} / {short(D.tokenB!)}
            </p>
          </div>
        )}
      </section>
    </>
  );
}
