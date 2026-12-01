import Rail from "@/components/Rail";
import Sounder from "@/components/Sounder";
import BookView from "@/components/Book";
import Contours from "@/components/Contours";
import { D, EXPLORER } from "@/lib/chain";

const LIMITS = [
  ["A rehearsal is a statement about now.", "A hook that changes after money is in is caught by the vault's probes and its own checks on every real move, not by the rehearsal that came before."],
  ["Upgrades hidden in storage.", "We read the hook's bytecode for proxy patterns. One of ten hooks listed as upgradeable on Ethereum was not visible that way."],
  ["Hooks that need setting up.", "Pools that need their own configuration reject our fresh test pool, so those hooks are reported as blocked, not as bad."],
  ["Real pools are not tested yet.", "We ran about 117 real hook contracts, but on fresh pools of our own. Rehearsing live pools with liquidity needs a log-capable RPC."],
  ["The curator's emergency exit.", "It has no post-check on purpose: a revert there would trap funds. A hook that fingerprints that exact call could take one capped slice."],
  ["Testnet shortcuts.", "Open-mint demo tokens, and one key acting as owner and curator. A real deployment splits those roles."],
];

const Q = (a: string, b: string) => (
  <li key={a}>
    <h3>{a}</h3>
    <p>{b}</p>
  </li>
);

export default function Page() {
  return (
    <>
      <Rail />
      <header className="hero">
        <Contours />
        <div className="hero-inner">
          <div className="hero-copy">
            <p className="eyebrow light">Uniswap v4 · curated vault · Unichain Sepolia</p>
            <h1>
              Sound the pool <em>before</em> you sail in.
            </h1>
            <p className="lede">
              Some v4 hooks keep a cut when you withdraw, or never let you. Leadline rehearses a deposit and a withdrawal through the hook, reads what actually comes back, and undoes it. A curated vault that uses it only puts depositors' money where it can get out.
            </p>
            <p className="hero-meta">
              <span>Project HK-UHI11-1301</span>
              <span>Active Management &amp; Curation</span>
            </p>
          </div>
          <Sounder />
        </div>
        <svg className="waterline" viewBox="0 0 1440 120" preserveAspectRatio="none" aria-hidden>
          <path d="M0,70 C180,20 320,110 520,70 C720,30 860,100 1060,62 C1210,34 1330,64 1440,48 L1440,120 L0,120 Z" />
        </svg>
      </header>

      <main>
        <section id="book" className="band">
          <div className="wrap">
            <p className="eyebrow">The vault's book · live</p>
            <h2 className="h2">What the vault holds, and when it last checked.</h2>
            <p className="prose">Depositors hold shares of the vault's idle tokens and its positions, in kind. The curator may only choose amounts and timing inside the pools the owner approved, and only when the rehearsal at that moment passes.</p>
            <BookView />
          </div>
        </section>

        <section id="method" className="band band-deep">
          <div className="wrap">
            <p className="eyebrow light">How a sounding works</p>
            <h2 className="h2 light">Do it for real, read the result, undo it.</h2>
            <ol className="steps">
              <li><span className="step-k">Add</span><p>A real deposit through Uniswap's PositionManager, made from the same address the vault itself uses, so the hook sees the actor it will really face.</p></li>
              <li><span className="step-k">Remove</span><p>Both exits the vault could take, decrease and burn. We record what came back and what the hook kept for itself.</p></li>
              <li><span className="step-k">Undo</span><p>The whole transaction reverts and hands back a report. The pool and the money are exactly as they were.</p></li>
            </ol>
            <div className="guards">
              <div><h3>At the door</h3><p>The vault repeats the rehearsal inside the same transaction as every entry and refuses unless it passes.</p></div>
              <div><h3>While inside</h3><p>Anyone can probe a position. A failed probe quarantines it and pauses deposits until the exit is clean again.</p></div>
              <div><h3>On the way out</h3><p>Each withdrawal is measured against what a hook-free exit pays. A slice that pays less becomes the leaver's claim, never a silent fee.</p></div>
            </div>
          </div>
        </section>

        <section id="limits" className="band">
          <div className="wrap wrap-split">
            <div>
              <p className="eyebrow">Uncharted water</p>
              <h2 className="h2">What a sounding cannot see.</h2>
              <p className="prose">Stated here so nobody has to find it out later. Each item is also in the threat model with the test behind it.</p>
            </div>
            <ul className="limits">{LIMITS.map(([a, b]) => Q(a!, b!))}</ul>
          </div>
        </section>
      </main>

      <footer className="foot">
        <div className="wrap foot-grid">
          <div>
            <p className="foot-mark">Leadline</p>
            <p className="foot-note">A lead line is the weighted rope sailors drop to measure depth before they enter unknown water.</p>
          </div>
          <ul className="addr">
            {([
              ["Vault hook", D.LeadlineVaultHook],
              ["Verdict registry", D.VerdictRegistry],
              ["Exit simulator", D.ExitSimulator],
              ["Hook inspector", D.HookInspector],
              ["Revert fee adapter", D.RevertFeeQuoterAdapter],
            ] as const).map(([n, a]) => (
              <li key={n}>
                <span>{n}</span>
                <a href={`${EXPLORER}/address/${a}`} target="_blank" rel="noreferrer">{a}</a>
              </li>
            ))}
          </ul>
        </div>
      </footer>
    </>
  );
}
