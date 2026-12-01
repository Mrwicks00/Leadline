const pptxgen = require("pptxgenjs");
const fs = require("fs");
const pres = new pptxgen();
pres.layout = "LAYOUT_WIDE"; // 13.33 x 7.5
pres.title = "Leadline";
pres.author = "Lycantho";
pres.theme = { headFontFace: "Calibri", bodyFontFace: "Calibri" };

const INK = "1B2A31", MUTED = "5A6B73", ACC = "146F78", RED = "C2452A", GREEN = "1B8A6E", AMBER = "A97A1E", PALE = "EEF3F1";
const F = "Calibri";

pres.defineSlideMaster({
  title: "MAIN", background: { color: "FFFFFF" },
  slideNumber: { x: 12.3, y: 7.0, w: 0.5, h: 0.3, fontSize: 11, color: MUTED, fontFace: F, align: "right" },
  placeholders: [{ placeholder: { options: { name: "title", type: "title", x: 0.7, y: 0.45, w: 11.9, h: 0.9, fontSize: 34, bold: true, color: INK, fontFace: F, valign: "top", margin: 0 }, text: "" } }],
});

const bullets = (arr, o = {}) => arr.map((t, i) => ({ text: t, options: { bullet: true, breakLine: i < arr.length - 1, paraSpaceAfter: o.gap ?? 10 } }));
const tx = (s, t, o) => s.addText(t, Object.assign({ fontFace: F, color: INK, margin: 0, valign: "top", isTextBox: true }, o));
const img = (s, p, x, y, w, alt) => {
  const dim = fs.readFileSync(p); // PNG header: width at 16, height at 20
  const iw = dim.readUInt32BE(16), ih = dim.readUInt32BE(20);
  s.addImage({ path: p, x, y, w, h: (w * ih) / iw, altText: alt });
  return (w * ih) / iw;
};
const HEAD = (t) => ({ text: t, options: { bold: true, color: INK, fill: { color: PALE }, fontFace: F, fontSize: 15 } });
const border = { type: "solid", pt: 0.75, color: "CBD6D2" };

(async () => {
  // 1  title
  let s = pres.addSlide({ masterName: "MAIN" });
  tx(s, "Leadline", { x: 0.9, y: 2.0, w: 11, h: 1.3, fontSize: 72, bold: true, color: ACC });
  tx(s, "A vault that checks a pool's exit before it puts depositor money in", { x: 0.9, y: 3.4, w: 10.5, h: 1.2, fontSize: 28, color: INK });
  tx(s, "Uniswap v4 hooks  |  Unichain Sepolia  |  Project HK-UHI11-1301  |  Lycantho", { x: 0.9, y: 5.4, w: 11, h: 0.4, fontSize: 16, color: MUTED });
  s.addNotes("Leadline is a vault for Uniswap v4. The one thing it guarantees: the curator can't move depositor money into a pool the vault can't get back out of.");

  // 2  problem
  s = pres.addSlide({ masterName: "MAIN" });
  s.addText("The problem", { placeholder: "title" });
  tx(s, bullets([
    "Uniswap v4 pools can have a hook. A hook is custom code that runs when you add or remove liquidity.",
    "A hook can keep part of every withdrawal, make withdrawals fail, or change how it behaves after money is already in.",
    "Bots and vaults that move liquidity mostly pick pools by reading the hook's permission flags. A flag says the hook has a remove callback. It doesn't say what a withdrawal pays out.",
    "A curator carries that risk for the depositors. Nothing stops the curator, or a compromised curator bot, from putting depositor money into a pool it can't leave.",
  ], { gap: 14 }), { x: 0.7, y: 1.6, w: 6.6, h: 5.0, fontSize: 19 });
  s.addTable([
    [HEAD("Put in 100, same kind of flags"), HEAD("Take out")],
    [{ text: "Plain hook", options: { fontSize: 16 } }, { text: "about 100", options: { fontSize: 16, color: GREEN, bold: true } }],
    [{ text: "Exit fee hook", options: { fontSize: 16 } }, { text: "95", options: { fontSize: 16, color: AMBER, bold: true } }],
    [{ text: "Exit lock hook", options: { fontSize: 16 } }, { text: "reverts, nothing", options: { fontSize: 16, color: RED, bold: true } }],
  ], { x: 7.9, y: 1.75, w: 4.7, colW: [2.9, 1.8], rowH: [0.55, 0.6, 0.6, 0.6], fontFace: F, color: INK, border, valign: "middle", margin: [0.04, 0.12, 0.04, 0.12] });
  tx(s, "These are three of our own demo hooks, measured on Unichain Sepolia.", { x: 7.9, y: 4.5, w: 4.7, h: 0.8, fontSize: 14, color: MUTED });
  s.addNotes("This is what we noticed. Everyone checks flags. Flags don't tell you what the exit pays. The three hooks in the table all have removal callbacks.");

  // 3  idea
  s = pres.addSlide({ masterName: "MAIN" });
  s.addText("The idea: try the exit first", { placeholder: "title" });
  tx(s, bullets([
    "Before money moves, Leadline runs a real deposit and a real withdrawal through the hook, using Uniswap's own PositionManager.",
    "It measures what went in, what came back and what the hook kept, for both exits the vault can use (decrease and burn).",
    "Then the whole transaction reverts. Nothing is spent and the pool is left as it was.",
    "The curator gets numbers: PASS, or BLOCK with the reason (fee, lock, deposit fails, out of gas).",
    "The vault runs the same check itself in the same transaction as the move, so the curator can't skip it.",
  ], { gap: 12 }), { x: 0.7, y: 1.6, w: 11.9, h: 3.4, fontSize: 19 });
  ["Add liquidity", "Remove it", "Revert with a report"].forEach((t, i) => {
    const x = 0.7 + i * 4.1;
    s.addShape(pres.ShapeType.rect, { x, y: 5.4, w: 3.5, h: 0.95, fill: { color: PALE }, line: { color: "CBD6D2", width: 0.75 } });
    tx(s, t, { x, y: 5.4, w: 3.5, h: 0.95, fontSize: 20, bold: true, align: "center", valign: "middle", color: ACC });
    if (i < 2) s.addShape(pres.ShapeType.line, { x: x + 3.55, y: 5.875, w: 0.5, h: 0, line: { color: MUTED, width: 1.5, endArrowType: "triangle" } });
  });
  s.addNotes("The core is execution. We don't read flags. We do the deposit and the withdrawal for real, measure, and revert.");

  // 4  parts
  s = pres.addSlide({ masterName: "MAIN" });
  s.addText("What we built", { placeholder: "title" });
  const R = (a, b) => [{ text: a, options: { bold: true, fontSize: 17 } }, { text: b, options: { fontSize: 16 } }];
  s.addTable([
    [HEAD("Part"), HEAD("What it does")],
    R("Simulator", "Runs the deposit and the withdrawal and reports what came back."),
    R("Inspector", "Reads the hook's bytecode (upgradeable? delegatecall?) and gives it a tier, T0 to T3."),
    R("Registry", "Public record of the latest result per pool. Four test shapes, worst one counts, results expire fast."),
    R("Vault", "Curated vault. Shares are a slice of its positions. It re-checks every move itself."),
    R("Revert adapter", "Answers Revert's lender about fees from the registry. Has a version that never reverts."),
    R("Curator bot", "Keeps results fresh, enters only pools that pass, probes old positions."),
    R("Website", "Pick a pool, see the report. Reads straight from the deployed contracts."),
  ], { x: 0.7, y: 1.6, w: 11.9, colW: [2.4, 9.5], rowH: [0.5, 0.62, 0.62, 0.62, 0.62, 0.62, 0.62, 0.62], fontFace: F, color: INK, border, valign: "middle", margin: [0.04, 0.12, 0.04, 0.12] });
  s.addNotes("Seven pieces. The vault is the one that matters for depositors. The others feed it or show it.");

  // 5  vault protections
  s = pres.addSlide({ masterName: "MAIN" });
  s.addText("How the vault protects depositors", { placeholder: "title" });
  tx(s, bullets([
    "Only pools the owner approved. The curator picks amounts and timing, nothing else.",
    "On entry the vault repeats the rehearsal itself, as itself. Real moves run under the same gas cap as the rehearsal, so a hook can't tell them apart.",
    "Positions are probed as they age. A failed probe quarantines the position and pauses deposits until its exit is clean.",
    "Every deposit and withdrawal is compared with what a hook-free move would give. A slice that pays less is not taken silently.",
    "A stuck position can't block everyone. The person leaving gets the rest, and the stuck slice becomes their claim.",
    "Position caps, and a small first tranche into any new pool.",
  ], { gap: 13 }), { x: 0.7, y: 1.6, w: 11.9, h: 5.2, fontSize: 20 });
  s.addNotes("Each of these came from a weakness we found and fixed. A rehearsal only shows what happens now, so the vault also probes, measures each real move, and bounds the damage.");

  // 6  tests
  s = pres.addSlide({ masterName: "MAIN" });
  s.addText("How we tested it", { placeholder: "title" });
  tx(s, bullets([
    "190 contract tests, passing. Most run on a fork of the real Unichain Sepolia contracts.",
    "Unit tests, fuzz tests and four invariants: nobody withdraws more than they put in, the curator holds nothing, every position is in an approved pool, and everyone can always leave. Biggest run: 1,200 random calls each.",
    "Each weakness we found got a test. For most of them we also removed the fix on purpose to check the test fails.",
    "Curator bot: 12 tests, and a live run on the deployed contracts.",
  ], { gap: 12 }), { x: 0.7, y: 1.6, w: 5.5, h: 5.2, fontSize: 17 });
  const h1 = img(s, "shots/forge_summary.png", 6.6, 1.6, 5.8, "forge test summary: every suite passed");
  img(s, "shots/bot_tests.png", 6.6, 1.6 + h1 + 0.25, 3.7, "bot test output: 12 passed");
  s.addNotes("Show the screenshot: every suite green. Say the numbers: 190 contract tests, 12 bot tests.");

  // 7  hostile hooks
  s = pres.addSlide({ masterName: "MAIN" });
  s.addText("Hooks we wrote to break it", { placeholder: "title" });
  const A = (a, b, c) => [{ text: a, options: { bold: true, fontSize: 15 } }, { text: b, options: { fontSize: 15, color: c } }];
  s.addTable([
    [HEAD("What the hook does"), HEAD("What happened")],
    A("Honest only to the public simulator", "Caught. Public rehearsals run from a fresh address each time.", GREEN),
    A("Honest only to one caller or tx.origin", "Caught. The vault rehearses as itself and measures real moves.", GREEN),
    A("Charges only small deposits or withdrawals", "Caught. Each real move is checked at its own size.", GREEN),
    A("Tells a rehearsal from a real move by gas left", "Our test found it. Fixed: real moves use the rehearsal's gas cap.", GREEN),
    A("Upgradeable proxy", "Tier T3, blocked by default.", GREEN),
    A("Burns all its gas, huge revert data, reenters", "Contained. Reported as a block, never a pass.", GREEN),
    A("Time bomb, admin flips a fee, age-based fee", "Not caught at entry. Probes quarantine it later. Loss limited to one tranche.", AMBER),
  ], { x: 0.7, y: 1.6, w: 11.9, colW: [5.0, 6.9], rowH: [0.48, 0.62, 0.62, 0.62, 0.62, 0.5, 0.62, 0.7], fontFace: F, color: INK, border, valign: "middle", margin: [0.04, 0.12, 0.04, 0.12] });
  s.addNotes("All of these are in the test suite. The last row is the honest limit. A rehearsal can't see the future, so we limit the damage and catch it.");

  // 8  real hooks
  s = pres.addSlide({ masterName: "MAIN" });
  s.addText("Real hooks we ran it against", { placeholder: "title" });
  tx(s, [
    { text: "Ethereum mainnet: 57 real hooks", options: { bold: true, fontSize: 17, breakLine: true } },
    { text: "18 pass the full rehearsal, 6 fail on add (they need pool setup), 33 won't create a plain test pool.", options: { fontSize: 15, breakLine: true, paraSpaceAfter: 9 } },
    { text: "Passed: VolatilityGuardHookV2, AICEHook, HaloHook, LauncherHook x2, FairTradeHook x2, OneTimeLaunchHookTemplate x2, UniswapV4Hook x4, FlywheelV4Hook, AsteroidHook, ToshisHook, AdaptivePoolPolicyHookV1, UpegHook. VolatilityGuardHookV2, AICEHook and HaloHook have return-delta flags and still pay out in full.", options: { fontSize: 14, breakLine: true, paraSpaceAfter: 9 } },
    { text: "Failed on add: EtherRLHook, MultiPoolsHook x3, FomoHook, M0 Tick Range Hook.", options: { fontSize: 14 } },
  ], { x: 0.7, y: 1.6, w: 6.0, h: 4.9 });
  tx(s, [
    { text: "Unichain mainnet: 60 real hooks", options: { bold: true, fontSize: 17, breakLine: true } },
    { text: "11 could be set up. 4 pass: EnhancedFeeDistributionHookV2, Counter, Aegis v3 Hook, LiquidityPenaltyHook. GridHook x4 pass the rehearsal but the inspector marks them T3 (delegatecall). TornadoHook and one EnhancedFeeDistributionHookV2 fail on add. EMADynamicFeeHook fails on exit.", options: { fontSize: 14, breakLine: true, paraSpaceAfter: 11 } },
    { text: "Inspector on 134 real hooks", options: { bold: true, fontSize: 17, breakLine: true } },
    { text: "9 safe hooks were flagged as proxies (BunniHook, EulerSwap, BDeFiHook, ...). We added an owner override for hooks whose only warning sign is a plain delegatecall. 1 of 10 upgradeable hooks was missed, because its upgrade is in storage.", options: { fontSize: 14, breakLine: true, paraSpaceAfter: 11 } },
    { text: "These ran on pools we created, not on live pools with liquidity.", options: { fontSize: 14, bold: true, color: AMBER } },
  ], { x: 7.1, y: 1.6, w: 5.5, h: 4.9 });
  s.addNotes("Say clearly: real hook code on fresh pools. Live pools with liquidity need an RPC that serves old logs.");

  // 9  live
  s = pres.addSlide({ masterName: "MAIN" });
  s.addText("Live on Unichain Sepolia", { placeholder: "title" });
  tx(s, bullets([
    "12 contracts deployed: vault, registry, simulator, inspector, Revert adapter, 4 demo hooks, 2 demo tokens.",
    "The curator bot ran against them. The plain hook was entered. The 5% fee hook and the exit lock hook were refused.",
    "On a fork: the owner turns a fee on in the admin hook, the probe quarantines the position, the vault refuses new entries, and the bot exits.",
    "The website runs the same rehearsal on demand and shows the vault's positions.",
  ], { gap: 12 }), { x: 0.7, y: 1.6, w: 5.2, h: 5.2, fontSize: 17 });
  img(s, "shots/site.png", 6.3, 1.6, 5.6, "the Leadline website showing a rehearsal result");
  s.addNotes("Demo order: open the site, plain hook passes. Click the 5% fee hook, blocked. Exit lock, blocked. Admin switch passes today. Flip the fee, sound it again, run the bot and show the quarantine.");

  // 10  limits
  s = pres.addSlide({ masterName: "MAIN" });
  s.addText("Limits and what is next", { placeholder: "title" });
  tx(s, [{ text: "Limits", options: { bold: true, fontSize: 22, breakLine: true, paraSpaceAfter: 8 } }].concat(bullets([
    "A rehearsal shows what happens now. Later changes are handled by probes and the vault's own checks.",
    "Upgrades kept in storage can't be seen from bytecode.",
    "Hooks that need their own pool setup read as blocked.",
    "Live pools with liquidity are not tested yet.",
    "The curator's emergency exit has no post-check, on purpose. A revert there would trap funds.",
    "The demo uses test tokens and one key as owner and curator.",
  ], { gap: 8 }).map((b) => (b.options.breakLine = true, b))), { x: 0.7, y: 1.6, w: 7.0, h: 5.2, fontSize: 17 });
  tx(s, [{ text: "Next", options: { bold: true, fontSize: 22, breakLine: true, paraSpaceAfter: 8 } }].concat(bullets([
    "Rehearse live pools with liquidity.",
    "Split the owner and curator keys.",
    "Independent review before mainnet.",
  ], { gap: 8 })), { x: 8.3, y: 1.6, w: 4.3, h: 3.0, fontSize: 17 });
  tx(s, "Code, tests, docs and deployed addresses are in the repo README.", { x: 8.3, y: 5.2, w: 4.3, h: 0.9, fontSize: 14, color: MUTED });
  s.addNotes("Say two of the limits out loud. Then what we would do next.");

  await pres.writeFile({ fileName: "Leadline-deck.pptx" });
  console.log("written");
})();
