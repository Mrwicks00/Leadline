const pptxgen = require("pptxgenjs");
const React = require("react");
const ReactDOMServer = require("react-dom/server");
const sharp = require("sharp");
const fa = require("react-icons/fa");
const { applyTheme } = require("/home/user/.claude/skills/synced/5babbb9e-b9e9-42a7-abde-e13644c8bb02_f08785fa-7dd0-457d-a9b6-5e1e2e1fe401/pptx/scripts/apply_theme.js");

const THEME = {
  name: "Leadline Survey",
  headFontFace: "Calibri",
  bodyFontFace: "Cambria",
  colors: { dk1: "0A2230", lt1: "FFFFFF", dk2: "0B3A47", lt2: "E8EFEA", accent1: "146F78", accent2: "52A89F", accent3: "ECCA8D", accent4: "1B9A7C", accent5: "B98625", accent6: "D94E29", hlink: "146F78", folHlink: "6B8590" },
};
const pres = new pptxgen();
pres.layout = "LAYOUT_WIDE"; // 13.33 x 7.5
pres.title = "Leadline: sound the pool before you sail in";
pres.author = "Lycantho";
pres.theme = { headFontFace: THEME.headFontFace, bodyFontFace: THEME.bodyFontFace };
const C = pres.SchemeColor;

async function icon(Comp, color, size = 256) {
  const svg = ReactDOMServer.renderToStaticMarkup(React.createElement(Comp, { color: "#" + color, size: String(size) }));
  const png = await sharp(Buffer.from(svg)).png().toBuffer();
  return "image/png;base64," + png.toString("base64");
}

// ---- layouts
pres.defineSlideMaster({
  title: "TITLE", background: { path: "assets/dusk.png" },
  objects: [],
});
pres.defineSlideMaster({
  title: "DARK", background: { path: "assets/deep.png" },
  objects: [{ text: { text: "Leadline  ·  HK-UHI11-1301", options: { x: 0.7, y: 6.95, w: 6, h: 0.3, fontSize: 10, color: C.accent2, margin: 0 } } }],
  slideNumber: { x: 12.1, y: 6.95, w: 0.6, h: 0.3, fontSize: 10, color: C.accent2, align: "right" },
  placeholders: [{ placeholder: { options: { name: "title", type: "title", x: 0.7, y: 0.5, w: 11.9, h: 1.0, fontSize: 36, bold: true, color: C.background1, valign: "top", margin: 0 }, text: "" } }],
});
pres.defineSlideMaster({
  title: "LIGHT", background: { color: C.background2 },
  objects: [{ text: { text: "Leadline  ·  HK-UHI11-1301", options: { x: 0.7, y: 6.95, w: 6, h: 0.3, fontSize: 10, color: C.accent1, margin: 0 } } }],
  slideNumber: { x: 12.1, y: 6.95, w: 0.6, h: 0.3, fontSize: 10, color: C.accent1, align: "right" },
  placeholders: [{ placeholder: { options: { name: "title", type: "title", x: 0.7, y: 0.5, w: 11.9, h: 1.0, fontSize: 36, bold: true, color: C.text1, valign: "top", margin: 0 }, text: "" } }],
});

const verdictColor = { PASS: C.accent4, "BLOCK FEE": C.accent5, "BLOCK LOCK": C.accent6 };
const FOOT = (s, t) => s.addNotes(t);

(async () => {
  const ic = {
    cut: await icon(fa.FaPercent, "FFFFFF"), lock: await icon(fa.FaLock, "FFFFFF"), clock: await icon(fa.FaClock, "FFFFFF"),
    plus: await icon(fa.FaPlus, "0A2230"), minus: await icon(fa.FaMinus, "0A2230"), undo: await icon(fa.FaUndo, "0A2230"),
    door: await icon(fa.FaDoorOpen, "FFFFFF"), eye: await icon(fa.FaEye, "FFFFFF"), out: await icon(fa.FaSignOutAlt, "FFFFFF"),
  };

  // 1 ── title
  let s = pres.addSlide({ masterName: "TITLE" });
  s.addText("UHI11  ·  ACTIVE MANAGEMENT & CURATION", { x: 0.9, y: 0.8, w: 9, h: 0.35, fontSize: 12, color: C.accent3, charSpacing: 3, margin: 0, isTextBox: true, objectName: "Eyebrow" });
  s.addText([{ text: "Sound the pool ", options: { bold: true } }, { text: "before", options: { italic: true, fontFace: "Cambria", color: C.accent3 } }, { text: " you sail in", options: { bold: true } }], { x: 0.9, y: 1.5, w: 8.6, h: 2.5, fontSize: 60, color: C.background1, fontFace: "Calibri", valign: "top", margin: 0, isTextBox: true, objectName: "Title" });
  s.addText("Leadline is a curated Uniswap v4 vault whose curator cannot move depositor money into a pool it cannot safely exit. Before any money moves, it rehearses a real deposit and a real withdrawal through the hook, reads what comes back, and undoes it.", { x: 0.9, y: 4.2, w: 7.4, h: 1.5, fontSize: 18, color: C.background1, margin: 0, isTextBox: true, objectName: "Subtitle" });
  s.addText("Project ID HK-UHI11-1301   ·   Live on Unichain Sepolia   ·   Lycantho", { x: 0.9, y: 6.75, w: 9, h: 0.3, fontSize: 12, color: C.background2, margin: 0, isTextBox: true, objectName: "Footer" });
  FOOT(s, "One sentence: a vault whose curator physically cannot put depositor money into a pool it can't get out of. Everything else is how we make that true.");

  // 2 ── problem
  pres.addSection({ title: "Problem" });
  s = pres.addSlide({ masterName: "LIGHT", sectionTitle: "Problem" });
  s.addText("Hooks can take your exit, and flags won't tell you", { placeholder: "title" });
  s.addText("Curators, rebalancers, vaults and lenders decide whether to enter a pool from its permission flags. A flag says a hook has removal callbacks. It does not say what the withdrawal pays.", { x: 0.7, y: 1.55, w: 11.6, h: 0.95, fontSize: 18, color: C.text2, margin: 0, isTextBox: true, objectName: "Lede" });
  const cards = [
    [ic.cut, C.accent5, "It takes a cut", "A return-delta hook keeps a share of every withdrawal. Put 100 in, get 95 out."],
    [ic.lock, C.accent6, "It never lets go", "The hook's removal callback reverts. Anything deposited is stuck."],
    [ic.clock, C.accent1, "It changes later", "Honest at entry, then an owner flips a fee on, or the fee starts after N blocks."],
  ];
  cards.forEach(([img, col, h, t], i) => {
    const x = 0.7 + i * 4.0;
    s.addShape(pres.ShapeType.roundRect, { x, y: 2.9, w: 3.7, h: 3.2, fill: { color: C.background1 }, line: { color: C.background2, width: 0.5 }, rectRadius: 0.12, shadow: { type: "outer", color: "0A2230", opacity: 0.12, blur: 10, offset: 3, angle: 90 }, objectName: "Card" + i });
    s.addShape(pres.ShapeType.ellipse, { x: x + 0.3, y: 3.2, w: 0.75, h: 0.75, fill: { color: col }, line: { type: "none" }, objectName: "IconDisc" + i });
    s.addImage({ data: img, x: x + 0.51, y: 3.41, w: 0.33, h: 0.33, altText: h });
    s.addText(h, { x: x + 0.3, y: 4.2, w: 3.1, h: 0.45, fontSize: 22, bold: true, fontFace: "Calibri", color: C.text1, margin: 0, isTextBox: true });
    s.addText(t, { x: x + 0.3, y: 4.75, w: 3.1, h: 1.2, fontSize: 16, color: C.text2, margin: 0, valign: "top", isTextBox: true });
  });
  FOOT(s, "Flag-only scanners can say 'this hook has removal callbacks'. That doesn't tell an automated vault whether the exit works. Three ways it goes wrong: a cut, a lock, or a change after you're in.");

  // 3 ── idea
  pres.addSection({ title: "Idea" });
  s = pres.addSlide({ masterName: "DARK", sectionTitle: "Idea" });
  s.addText("Do it for real, read the result, undo it", { placeholder: "title" });
  const steps = [[ic.plus, "Add", "A real deposit through Uniswap's PositionManager, from the same address the vault itself uses, so the hook sees the actor it will really face."], [ic.minus, "Remove", "Both exits the vault could take: decrease and burn. We record what came back and what the hook kept."], [ic.undo, "Undo", "The whole transaction reverts and hands back a report. The pool and the money are exactly as they were."]];
  steps.forEach(([img, h, t], i) => {
    const x = 0.7 + i * 4.05;
    s.addShape(pres.ShapeType.ellipse, { x, y: 2.0, w: 0.8, h: 0.8, fill: { color: C.accent3 }, line: { type: "none" }, objectName: "StepDisc" + i });
    s.addImage({ data: img, x: x + 0.22, y: 2.22, w: 0.36, h: 0.36, altText: h });
    if (i < 2) s.addShape(pres.ShapeType.line, { x: x + 0.95, y: 2.4, w: 2.9, h: 0, line: { color: C.accent3, width: 1.25, dashType: "dash" }, objectName: "StepLine" + i });
    s.addText(h, { x, y: 3.1, w: 3.7, h: 0.6, fontSize: 32, bold: true, fontFace: "Calibri", color: C.accent3, margin: 0, isTextBox: true });
    s.addText(t, { x, y: 3.8, w: 3.6, h: 1.8, fontSize: 17, color: C.background1, margin: 0, valign: "top", isTextBox: true });
  });
  s.addText("Real path  ·  both exits  ·  bounded gas and returndata  ·  a hook that burns its gas is a block, never a pass", { x: 0.7, y: 6.0, w: 11.9, h: 0.5, fontSize: 15, italic: true, color: C.accent2, margin: 0, isTextBox: true });
  FOOT(s, "This is the core. Not reading flags. Executing the exit through the real path and measuring. Because it reverts, nothing is spent.");

  // 4 ── report
  s = pres.addSlide({ masterName: "LIGHT", sectionTitle: "Idea" });
  s.addText("What a sounding tells you", { placeholder: "title" });
  const H = (t) => ({ text: t, options: { bold: true, color: C.background1, fill: { color: C.text2 }, fontFace: "Calibri", fontSize: 14 } });
  const row = (a, b, v, d, t) => [
    { text: a, options: { bold: true, fontFace: "Calibri", fontSize: 16 } }, { text: b, options: { fontSize: 15 } },
    { text: v, options: { bold: true, fontFace: "Calibri", fontSize: 16, color: verdictColor[v] } }, { text: d, options: { fontSize: 14 } }, { text: t, options: { fontFace: "Courier New", fontSize: 13 } },
  ];
  s.addTable([
    [H("Demo hook (live)"), H("The hook keeps"), H("Verdict"), H("What the vault does"), H("Tier")],
    row("Plain hook", "nothing (0 bps)", "PASS", "Enters", "T1"),
    row("5% exit fee", "5.00% of every exit", "BLOCK FEE", "Refuses to enter", "T2"),
    row("Exit lock", "everything: exit reverts", "BLOCK LOCK", "Refuses to enter", "T1"),
    row("Admin switch", "nothing today; 20% after its owner flips it", "PASS", "Enters; the probe quarantines it after the flip", "T2"),
  ], { x: 0.7, y: 1.7, w: 11.9, colW: [2.2, 3.2, 1.7, 3.9, 0.9], rowH: [0.5, 0.75, 0.75, 0.75, 0.95], fontFace: "Cambria", color: C.text1, fill: { color: C.background1 }, border: { type: "solid", pt: 0.5, color: C.background2 }, valign: "middle", margin: [0.05, 0.12, 0.05, 0.12], objectName: "Soundings" });
  s.addText("Measured on Unichain Sepolia by the same code the vault runs. A plain hook has removal callbacks too: a flag-only scanner would have refused it.", { x: 0.7, y: 5.95, w: 11.9, h: 0.7, fontSize: 16, italic: true, color: C.text2, margin: 0, isTextBox: true });
  FOOT(s, "These four are live on Unichain Sepolia and the page on the site shows them. The plain hook has removal flags and still passes. The admin switch is the interesting one: it's honest today.");

  // 5 ── system
  pres.addSection({ title: "System" });
  s = pres.addSlide({ masterName: "LIGHT", sectionTitle: "System" });
  s.addText("Four parts, one rule: the vault checks for itself", { placeholder: "title" });
  const box = (x, y, w, h, title, sub, fillc, txt) => {
    s.addShape(pres.ShapeType.roundRect, { x, y, w, h, fill: { color: fillc }, line: { type: "none" }, rectRadius: 0.1, shadow: { type: "outer", color: "0A2230", opacity: 0.12, blur: 8, offset: 2, angle: 90 }, objectName: "Box " + title });
    s.addText([{ text: title, options: { bold: true, fontFace: "Calibri", fontSize: 17, breakLine: true } }, { text: sub, options: { fontSize: 13 } }], { x: x + 0.15, y, w: w - 0.3, h, color: txt, valign: "middle", margin: 0, isTextBox: true });
  };
  const arrow = (x1, y1, x2, y2) => s.addShape(pres.ShapeType.line, { x: x1, y: y1, w: x2 - x1, h: y2 - y1, line: { color: C.accent1, width: 1.75, endArrowType: "triangle" }, objectName: "Arrow" });
  box(0.7, 1.75, 3.0, 1.2, "Curator bot", "asks, never overrides", C.background1, C.text1);
  box(5.0, 1.75, 3.2, 1.2, "VerdictRegistry", "public verdicts; worst of 4 shapes", C.accent1, C.background1);
  box(9.5, 1.75, 3.1, 0.55, "ExitSimulator", "", C.text2, C.background1);
  box(9.5, 2.4, 3.1, 0.55, "HookInspector", "", C.text2, C.background1);
  arrow(3.75, 2.35, 4.95, 2.35); arrow(8.25, 2.35, 9.45, 2.35);
  box(0.7, 3.65, 7.5, 1.35, "LeadlineVaultHook", "repeats the rehearsal as itself in the same transaction, then checks the real move against a same-instant reference", C.accent3, C.text1);
  arrow(2.2, 3.0, 2.2, 3.6);
  box(9.5, 3.65, 3.1, 1.35, "Uniswap v4", "PoolManager + PositionManager", C.background1, C.text1);
  arrow(8.25, 4.3, 9.45, 4.3);
  box(0.7, 5.45, 3.0, 1.1, "Lender (Revert)", "values positions", C.background1, C.text1);
  box(5.0, 5.45, 3.2, 1.1, "RevertFeeQuoterAdapter", "fees only, fails closed", C.accent2, C.text1);
  arrow(3.75, 6.0, 4.95, 6.0);
  s.addText("reads", { x: 8.3, y: 5.85, w: 1.0, h: 0.35, fontSize: 13, italic: true, color: C.text2, margin: 0, isTextBox: true });
  s.addShape(pres.ShapeType.line, { x: 6.6, y: 3.0, w: 0, h: 2.4, line: { color: C.accent1, width: 1.25, dashType: "dash" }, objectName: "ReadsLine" });
  FOOT(s, "The registry is a public signal. The vault doesn't trust it: it re-runs the rehearsal itself, as itself, inside the same transaction as the move. The adapter is the integration for Revert's lender.");

  // 6 ── guards
  s = pres.addSlide({ masterName: "DARK", sectionTitle: "System" });
  s.addText("Three checks between a deposit and a loss", { placeholder: "title" });
  const gs = [[ic.door, "At the door", "The vault repeats the rehearsal inside the same transaction as every entry and refuses unless it passes. Only pools the owner approved, within position caps."], [ic.eye, "While inside", "Anyone can probe a position. A failed probe quarantines it and pauses deposits until the exit is clean again. Time bombs and admin flips end up here."], [ic.out, "On the way out", "Each withdrawal is measured against what a hook-free exit pays. A slice that pays less becomes the leaver's claim, never a silent fee, and never blocks others."]];
  gs.forEach(([img, h, t], i) => {
    const x = 0.7 + i * 4.05;
    s.addShape(pres.ShapeType.roundRect, { x, y: 1.9, w: 3.8, h: 3.75, fill: { color: C.text1, transparency: 35 }, line: { color: C.accent2, width: 0.75 }, rectRadius: 0.12, objectName: "Guard" + i });
    s.addShape(pres.ShapeType.ellipse, { x: x + 0.3, y: 2.2, w: 0.75, h: 0.75, fill: { color: C.accent1 }, line: { type: "none" }, objectName: "GuardDisc" + i });
    s.addImage({ data: img, x: x + 0.5, y: 2.4, w: 0.35, h: 0.35, altText: h });
    s.addText(h, { x: x + 0.3, y: 3.15, w: 3.2, h: 0.5, fontSize: 24, bold: true, fontFace: "Calibri", color: C.accent3, margin: 0, isTextBox: true });
    s.addText(t, { x: x + 0.3, y: 3.75, w: 3.25, h: 1.8, fontSize: 15, color: C.background1, margin: 0, valign: "top", isTextBox: true });
  });
  s.addText("Shares are pro-rata liquidity in kind, never priced from spot.  The curator picks amounts and timing, nothing else.", { x: 0.7, y: 5.95, w: 11.9, h: 0.5, fontSize: 15, italic: true, color: C.accent2, margin: 0, isTextBox: true });
  FOOT(s, "A rehearsal is a statement about now. So the vault checks again at entry, keeps probing while the money is inside, and measures every real exit. The third check means a hook can't quietly charge a depositor.");

  // 7 ── live
  pres.addSection({ title: "Evidence" });
  s = pres.addSlide({ masterName: "LIGHT", sectionTitle: "Evidence" });
  s.addText("Live on Unichain Sepolia, and used", { placeholder: "title" });
  const stats = [["12", "contracts deployed, vault at a mined hook address"], ["190", "contract tests, plus 4 invariants at 1,200 random calls each"], ["117", "real hook contracts rehearsed on mainnet forks"]];
  stats.forEach(([n, l], i) => {
    const y = 1.75 + i * 1.6;
    s.addText(n, { x: 0.7, y, w: 2.3, h: 1.2, fontSize: 66, bold: true, fontFace: "Calibri", color: C.accent1, margin: 0, valign: "middle", isTextBox: true });
    s.addText(l, { x: 3.0, y, w: 3.6, h: 1.2, fontSize: 16, color: C.text2, margin: 0, valign: "middle", isTextBox: true });
  });
  s.addShape(pres.ShapeType.roundRect, { x: 7.0, y: 1.7, w: 5.6, h: 4.85, fill: { color: C.text1 }, line: { type: "none" }, rectRadius: 0.1, objectName: "LogPanel" });
  s.addText("curator bot, live run", { x: 7.3, y: 1.85, w: 5.0, h: 0.35, fontSize: 12, color: C.accent3, margin: 0, isTextBox: true });
  const log = [
    "[normal-hook]  PASS  T1  0 bps", "[normal-hook]  ENTERED",
    "[exit-fee 5%]  BLOCK_FEE  500 bps", "[exit-fee 5%]  SKIP: not entering",
    "[exit-lock]    BLOCK_LOCK", "[exit-lock]    SKIP: not entering",
    "[admin-flip]   PASS  T2  ENTERED", "",
    "on a fork, after the owner flips the fee:", "[admin-flip]   BLOCK_FEE  2000 bps", "position #1 probed -> QUARANTINED", "vault: Quarantined(1) for new entries", "position #1 exited by the bot",
  ];
  s.addText(log.map((t, i) => ({ text: t, options: { breakLine: i < log.length - 1, color: t.includes("BLOCK") || t.includes("QUARANTINED") || t.includes("Quarantined") ? "F08A6B" : t.startsWith("on a fork") ? "ECCA8D" : "E8EFEA" } })), { x: 7.3, y: 2.3, w: 5.1, h: 4.1, fontFace: "Courier New", fontSize: 13, valign: "top", margin: 0, paraSpaceAfter: 3, isTextBox: true });
  FOOT(s, "Everything on the left is real and in the repo. The log on the right: the first seven lines are from the live Unichain Sepolia run; the flip story was run on an anvil fork of Unichain Sepolia and is labelled that way.");

  // 8 ── real hooks
  s = pres.addSlide({ masterName: "LIGHT", sectionTitle: "Evidence" });
  s.addText("Run on real hooks, not only ours", { placeholder: "title" });
  s.addChart(pres.charts.BAR, [{ name: "Hooks", labels: ["T0 no liquidity callbacks", "T1 callbacks only", "T2 return-delta or admin", "T3 upgrade signal"], values: [74, 22, 20, 18] }], {
    x: 0.7, y: 1.65, w: 6.2, h: 4.9, barDir: "bar", chartColors: [C.accent1], showTitle: true, title: "Inspector tiers on 134 real Ethereum hooks", titleFontSize: 15, titleColor: C.text1, titleFontFace: "+mn-lt",
    showValue: true, dataLabelPosition: "outEnd", dataLabelColor: C.text1, dataLabelFontSize: 13, dataLabelFontFace: "+mn-lt", catAxisLabelColor: C.text2, catAxisLabelFontSize: 13, catAxisLabelFontFace: "+mn-lt", catAxisOrientation: "maxMin", valAxisHidden: true, valGridLine: { style: "none" }, catGridLine: { style: "none" }, showLegend: false,
  });
  const pts = [["18 of 57", "Ethereum hooks pass the full rehearsal. 7 have removal flags, 3 have return-delta flags and pass at 0 bps."], ["9", "safe hooks were wrongly tiered as proxies (BunniHook, EulerSwap, more). The vault owner can accept them; real proxies never."], ["Fresh pools", "Real hook code was rehearsed on pools we created, not on live pools with liquidity. That is the next step."]];
  pts.forEach(([b, t], i) => {
    const y = 1.75 + i * 1.65;
    s.addText(b, { x: 7.3, y, w: 5.3, h: 0.55, fontSize: 28, bold: true, fontFace: "Calibri", color: i === 2 ? C.accent5 : C.accent1, margin: 0, isTextBox: true });
    s.addText(t, { x: 7.3, y: y + 0.6, w: 5.3, h: 0.95, fontSize: 15, color: C.text2, margin: 0, valign: "top", isTextBox: true });
  });
  FOOT(s, "Be upfront about the caveat. These are real deployed hook contracts, rehearsed by our real code, but on fresh pools we created: public RPCs can't list live pools. 60 more Unichain hooks were tried the same way; 11 could be set up, 4 pass.");

  // 9 ── hostile
  s = pres.addSlide({ masterName: "LIGHT", sectionTitle: "Evidence" });
  s.addText("Hooks we wrote to break it", { placeholder: "title" });
  const R = (a, b, ok) => [{ text: a, options: { bold: true, fontFace: "Calibri", fontSize: 14 } }, { text: b, options: { fontSize: 14, color: ok === 0 ? C.accent4 : ok === 1 ? C.accent5 : C.text1 } }];
  s.addTable([
    [H("Attack"), H("Result")],
    R("Honest only to the public simulator", "Caught: every public rehearsal runs from a fresh one-off address", 0),
    R("Honest only to a whitelisted caller or tx.origin", "Caught: the vault rehearses as itself; real moves are measured", 0),
    R("Charges only small deposits or withdrawals", "Caught: each real move is checked at its own size", 0),
    R("Tells a rehearsal from a real move by gas left", "Found by our own test, fixed: real moves use the rehearsal's gas cap", 0),
    R("Upgradeable proxy", "Tier T3: blocked by default", 0),
    R("Gas griefer, returndata bomb, reentrancy", "Contained: reported as a block, never a pass", 0),
    R("Time bomb, admin flip, age-based fee", "Not caught at entry. Probes quarantine it, loss capped at one tranche", 1),
  ], { x: 0.7, y: 1.6, w: 11.9, colW: [4.7, 7.2], rowH: [0.45, 0.62, 0.62, 0.62, 0.62, 0.5, 0.62, 0.62], fontFace: "Cambria", color: C.text1, fill: { color: C.background1 }, border: { type: "solid", pt: 0.5, color: C.background2 }, valign: "middle", margin: [0.04, 0.12, 0.04, 0.12], objectName: "Hostile" });
  FOOT(s, "These are our own hostile hooks written to attack the design, all in the test suite. The last row is the honest limit: a rehearsal can't see the future, so we bound the loss and detect it.");

  // 10 ── limits
  pres.addSection({ title: "Close" });
  s = pres.addSlide({ masterName: "DARK", sectionTitle: "Close" });
  s.addText("What it cannot see, stated up front", { placeholder: "title" });
  const lim = [["A rehearsal is about now.", "Later changes are caught by probes and the vault's own checks."], ["Storage-based upgrades.", "A bytecode scan missed 1 of 10 listed upgradeable hooks."], ["Hooks that need setup.", "They reject a fresh test pool, so they read as blocked, not bad."], ["Real pools untested.", "We need a log-capable RPC to rehearse live pools with liquidity."], ["The emergency exit.", "No post-check on purpose: a revert would trap funds."], ["Testnet shortcuts.", "Open-mint tokens; one key is owner and curator."]];
  lim.forEach(([h, t], i) => {
    const col = i % 2, r = Math.floor(i / 2);
    const x = 0.7 + col * 6.1, y = 1.75 + r * 1.65;
    s.addText(h, { x, y, w: 5.7, h: 0.5, fontSize: 22, bold: true, fontFace: "Calibri", color: C.accent3, margin: 0, isTextBox: true });
    s.addText(t, { x, y: y + 0.55, w: 5.7, h: 0.85, fontSize: 16, color: C.background1, margin: 0, valign: "top", isTextBox: true });
  });
  FOOT(s, "Every one of these is in the threat model with the test behind it. Say two of them out loud.");

  // 11 ── integrate / next
  s = pres.addSlide({ masterName: "LIGHT", sectionTitle: "Close" });
  s.addText("Use it, and what comes next", { placeholder: "title" });
  const use = [["Curators and rebalancers", "Call recordCanonical, read latest, enter only on PASS. Or run the vault and let it repeat the check itself."], ["Vaults", "Inherit the rehearsal engine and rehearse as yourself in the same transaction as the move."], ["Lenders (Revert)", "Register the adapter as a hook's fee quoter. tryQuote never reverts, so one bad pool can't block other valuations."]];
  use.forEach(([h, t], i) => {
    const y = 1.75 + i * 1.6;
    s.addText(h, { x: 0.7, y, w: 6.2, h: 0.5, fontSize: 22, bold: true, fontFace: "Calibri", color: C.accent1, margin: 0, isTextBox: true });
    s.addText(t, { x: 0.7, y: y + 0.55, w: 6.2, h: 0.95, fontSize: 16, color: C.text2, margin: 0, valign: "top", isTextBox: true });
  });
  s.addShape(pres.ShapeType.roundRect, { x: 7.5, y: 1.7, w: 5.1, h: 4.85, fill: { color: C.text2 }, line: { type: "none" }, rectRadius: 0.12, objectName: "NextPanel" });
  s.addText("Next", { x: 7.85, y: 1.95, w: 4.4, h: 0.5, fontSize: 24, bold: true, fontFace: "Calibri", color: C.accent3, margin: 0, isTextBox: true });
  s.addText([
    { text: "Rehearse live pools with liquidity", options: { bullet: true, breakLine: true } }, { text: "Split owner and curator keys", options: { bullet: true, breakLine: true } },
    { text: "Probe automatically, paid for by fees", options: { bullet: true, breakLine: true } }, { text: "Mainnet after an independent review", options: { bullet: true } },
  ], { x: 7.85, y: 2.6, w: 4.4, h: 2.3, fontSize: 18, color: C.background1, margin: 0, valign: "top", paraSpaceAfter: 10, isTextBox: true });
  s.addText("github.com/mrwicks00   ·   README, live page and deployed addresses in the repo", { x: 7.85, y: 5.4, w: 4.4, h: 0.9, fontSize: 14, italic: true, color: C.accent2, margin: 0, valign: "top", isTextBox: true });
  FOOT(s, "Close on how someone uses it today, and what we'd do next. Be specific about next: live pools first.");

  await pres.writeFile({ fileName: "Leadline-deck.pptx" });
  await applyTheme("Leadline-deck.pptx", THEME);
  console.log("written");
})();
