import { createPublicClient, http, parseAbi, keccak256, encodeAbiParameters, formatUnits } from "viem";
import dep from "./deployments.json";

export const RPC = process.env.NEXT_PUBLIC_RPC_URL ?? "https://sepolia.unichain.org";
export const EXPLORER = "https://unichain-sepolia.blockscout.com";
export const D = dep.leadline as Record<string, `0x${string}`>;

export const client = createPublicClient({ transport: http(RPC) });

const structs = [
  "struct PoolKey { address currency0; address currency1; uint24 fee; int24 tickSpacing; address hooks; }",
  "struct RehearseParams { PoolKey key; int24 tickLower; int24 tickUpper; uint128 liquidity; bytes hookData; }",
  "struct ExitReport { uint8 verdict; uint8 path; uint8 exitPath; bytes32 poolId; address hook; uint256 added0; uint256 added1; uint256 returned0; uint256 returned1; uint256 haircut0; uint256 haircut1; uint256 haircutBps; int256 hookClaims0; int256 hookClaims1; bool addReverted; bool removeReverted; bytes4 addRevertSelector; bytes4 removeRevertSelector; bool outOfGas; bool returndataTruncated; bool priceMoved; uint256 gasUsedAdd; uint256 gasUsedRemove; uint256 tokenId; uint64 blockNumber; bytes32 hookCodeHash; }",
  "struct Inspection { address hook; uint16 flags; bool liquidityCallbacks; bool returnDelta; uint256 codeSize; bytes32 codeHash; bool noCode; bool codeTooLarge; bool delegatecallOp; bool callcodeOp; bool eip1967Slot; bool eip1967Beacon; bool eip1167Clone; bool eip7702Delegated; bool hasOwner; address owner; bool accessControl; bool upgradeable; uint8 tier; }",
] as const;

export const simulatorAbi = parseAbi([...structs, "function rehearseBoth(RehearseParams p) returns (ExitReport decrease, ExitReport burn)"]);
export const registryAbi = parseAbi([...structs, "function canonicalParams(PoolKey key) view returns (RehearseParams)"]);
export const inspectorAbi = parseAbi([...structs, "function inspect(address hook) view returns (Inspection)"]);
export const vaultAbi = parseAbi([
  "function shares() view returns (address)",
  "function idleBalances() view returns (uint256 idle0, uint256 idle1)",
  "function positionCount() view returns (uint256)",
  "function probeMaxAge() view returns (uint256)",
  "function positionAt(uint256 i) view returns (bytes32 poolId, uint256 tokenId, uint128 liquidity, uint256 book0, uint256 book1, uint64 lastProbeBlock, bool quarantined, uint128 earmarked)",
]);
export const erc20Abi = parseAbi(["function totalSupply() view returns (uint256)"]);

export type Key = { currency0: `0x${string}`; currency1: `0x${string}`; fee: number; tickSpacing: number; hooks: `0x${string}` };
export const demoKey = (hook: `0x${string}`): Key => ({ currency0: D.tokenA!, currency1: D.tokenB!, fee: 3000, tickSpacing: 60, hooks: hook });

export const poolIdOf = (k: Key) =>
  keccak256(
    encodeAbiParameters(
      [{ type: "tuple", components: [{ type: "address" }, { type: "address" }, { type: "uint24" }, { type: "int24" }, { type: "address" }] }],
      [[k.currency0, k.currency1, k.fee, k.tickSpacing, k.hooks]],
    ),
  );

export type Preset = { id: string; name: string; hook: `0x${string}`; blurb: string };
export const PRESETS: Preset[] = [
  { id: "normal", name: "Plain hook", hook: D.hookNormal!, blurb: "Has removal callbacks, takes nothing" },
  { id: "fee", name: "5% exit fee", hook: D.hookExitFee500bps!, blurb: "Keeps 5% of every withdrawal" },
  { id: "lock", name: "Exit lock", hook: D.hookExitLock!, blurb: "Withdrawals revert" },
  { id: "flip", name: "Admin switch", hook: D.hookAdminFlip!, blurb: "Honest until its owner turns a fee on" },
];

export const VERDICTS = ["PASS", "BLOCK_FEE", "BLOCK_LOCK", "BLOCK_ADD", "BLOCK_FAILED"] as const;
export const TIERS = ["T0", "T1", "T2", "T3"] as const;
const SEVERITY = [0, 1, 2, 4, 3]; // PASS, FEE, LOCK, ADD, FAILED: higher = worse (matches the registry's combine)

export type Report = {
  verdict: number; added0: bigint; added1: bigint; returned0: bigint; returned1: bigint;
  haircutBps: bigint; addReverted: boolean; removeReverted: boolean; outOfGas: boolean; addSelector: string;
  gasUsedAdd: bigint; gasUsedRemove: bigint; blockNumber: bigint;
};
export type Sounding = {
  key: Key; poolId: `0x${string}`; decrease: Report; burn: Report;
  tier: number; upgradeable: boolean; delegatecall: boolean; hasOwner: boolean; returnDelta: boolean;
  note?: "no-code" | "no-pool";
  overall: "PASS" | "BLOCK_FEE" | "BLOCK_LOCK" | "BLOCK_ADD" | "BLOCK_FAILED" | "BLOCK_RISK";
  haircutBps: number; block: bigint;
};

/** Same rule as the registry's `combine`: worst exit wins; a passing rehearsal on a T3 hook (or T2 over 0.5%) is BLOCK_RISK. */
export function overallOf(dec: number, burn: number, tier: number, bps: number): Sounding["overall"] {
  const worst = SEVERITY[dec]! >= SEVERITY[burn]! ? dec : burn;
  if (worst !== 0) return VERDICTS[worst]!;
  if (tier === 3 || (tier === 2 && bps > 50)) return "BLOCK_RISK";
  return "PASS";
}

/** Rehearse deposit + both exits as a read-only call, then undo. Nothing is sent, nothing is spent. */
export class NoHook extends Error {}
export const POOL_NOT_INITIALIZED = "0x486aa307";

export async function sound(key: Key): Promise<Sounding> {
  const code = await client.getCode({ address: key.hooks });
  if (!code || code === "0x") throw new NoHook(`There is no contract at ${key.hooks} on Unichain Sepolia. This page rehearses hooks deployed on that chain.`);
  const params = await client.readContract({ address: D.VerdictRegistry!, abi: registryAbi, functionName: "canonicalParams", args: [key] });
  const [sim, ins, block] = await Promise.all([
    client.simulateContract({ address: D.ExitSimulator!, abi: simulatorAbi, functionName: "rehearseBoth", args: [params], gas: 45_000_000n }),
    client.readContract({ address: D.HookInspector!, abi: inspectorAbi, functionName: "inspect", args: [key.hooks] }),
    client.getBlockNumber(),
  ]);
  const [d, b] = sim.result;
  const pick = (r: typeof d): Report => ({
    verdict: Number(r.verdict), added0: r.added0, added1: r.added1, returned0: r.returned0, returned1: r.returned1,
    haircutBps: r.haircutBps, addReverted: r.addReverted, removeReverted: r.removeReverted, outOfGas: r.outOfGas, addSelector: r.addRevertSelector,
    gasUsedAdd: r.gasUsedAdd, gasUsedRemove: r.gasUsedRemove, blockNumber: r.blockNumber,
  });
  const decrease = pick(d), burn = pick(b);
  if (decrease.addReverted && decrease.addSelector === POOL_NOT_INITIALIZED)
    throw new NoHook("This hook has code, but no pool exists for it with the demo tokens (fee 0.30%, tick spacing 60). Create that pool on the PoolManager first, then sound it again.");
  const bps = Number(decrease.haircutBps > burn.haircutBps ? decrease.haircutBps : burn.haircutBps);
  const tier = Number(ins.tier);
  return {
    key, poolId: poolIdOf(key), decrease, burn, tier, upgradeable: ins.upgradeable, delegatecall: ins.delegatecallOp,
    hasOwner: ins.hasOwner, returnDelta: ins.returnDelta, overall: overallOf(decrease.verdict, burn.verdict, tier, bps),
    haircutBps: bps, block,
  };
}

export const fmt = (v: bigint, dp = 4) => {
  const s = formatUnits(v, 18);
  const [i, f = ""] = s.split(".");
  return dp === 0 ? i : `${i}.${(f + "0".repeat(dp)).slice(0, dp)}`;
};
export const short = (a: string, n = 4) => `${a.slice(0, n + 2)}…${a.slice(-n)}`;

export type Book = {
  block: bigint; supply: bigint; idle0: bigint; idle1: bigint; probeMaxAge: bigint;
  positions: { index: number; poolId: `0x${string}`; liquidity: bigint; book0: bigint; book1: bigint; lastProbe: bigint; quarantined: boolean; earmarked: bigint }[];
};
export async function readBook(): Promise<Book> {
  const v = { address: D.LeadlineVaultHook!, abi: vaultAbi } as const;
  const [block, sharesAddr, idle, n, probeMaxAge] = await Promise.all([
    client.getBlockNumber(),
    client.readContract({ ...v, functionName: "shares" }),
    client.readContract({ ...v, functionName: "idleBalances" }),
    client.readContract({ ...v, functionName: "positionCount" }),
    client.readContract({ ...v, functionName: "probeMaxAge" }),
  ]);
  const supply = await client.readContract({ address: sharesAddr, abi: erc20Abi, functionName: "totalSupply" });
  const positions = await Promise.all(
    Array.from({ length: Number(n) }, async (_, i) => {
      const p = await client.readContract({ ...v, functionName: "positionAt", args: [BigInt(i)] });
      return { index: i, poolId: p[0], liquidity: p[2], book0: p[3], book1: p[4], lastProbe: BigInt(p[5]), quarantined: p[6], earmarked: p[7] };
    }),
  );
  return { block, supply, idle0: idle[0], idle1: idle[1], probeMaxAge, positions };
}

// ───────────────────────── scanning real hooks on other chains
import { INSPECTOR_CODE } from "./inspectorCode";

export type ChainId = "sepolia" | "unichain" | "ethereum";
export const CHAINS: Record<ChainId, { label: string; rpc: string; explorer: string; mode: "rehearse" | "scan" }> = {
  sepolia: { label: "Unichain Sepolia", rpc: RPC, explorer: EXPLORER, mode: "rehearse" },
  unichain: { label: "Unichain", rpc: "https://mainnet.unichain.org", explorer: "https://uniscan.xyz", mode: "scan" },
  ethereum: { label: "Ethereum", rpc: "https://ethereum-rpc.publicnode.com", explorer: "https://etherscan.io", mode: "scan" },
};

/** Real hooks from the Uniswap hooklist, so there is something to paste. Names come from the hooklist. */
export const REAL_EXAMPLES: Record<"unichain" | "ethereum", { name: string; hook: `0x${string}`; why: string }[]> = {
  unichain: [
    { name: "Aegis v3 Hook", hook: "0x88c9ff9fc0b22cca42265d3f1d1c2c39e41cdacc", why: "Callbacks only, no warning signs" },
    { name: "LiquidityPenaltyHook", hook: "0x0050e651c7b8662f4e17c589b6387db8f7488503", why: "Can adjust what an exit pays" },
    { name: "BunniHook", hook: "0x000052423c1db6b7ff8641b85a7eefc7b2791888", why: "Delegates to a library: flagged T3" },
    { name: "Counter", hook: "0xcd5acbecd61727709729148ae770b3a390294ac0", why: "A simple example hook" },
  ],
  ethereum: [
    { name: "VolatilityGuardHookV2", hook: "0xd08933577167168a997142af2513f44ef4d1f5df", why: "Return-delta flag, can take a cut" },
    { name: "AICEHook", hook: "0xb92062274798f2732dca315cf7185884e7295d57", why: "Return-delta flag and an owner" },
    { name: "Claus", hook: "0x37bfb8ac7c960e558657871d41ca70e07e7dbfff", why: "A proxy: upgradeable code" },
    { name: "FairTradeHook", hook: "0xede8ec3dbb11055a736612e174ab7b0b41028ac0", why: "Has an owner() admin" },
  ],
};

const FLAG_NAMES: [number, string][] = [
  [13, "beforeInitialize"], [12, "afterInitialize"], [11, "beforeAddLiquidity"], [10, "afterAddLiquidity"],
  [9, "beforeRemoveLiquidity"], [8, "afterRemoveLiquidity"], [7, "beforeSwap"], [6, "afterSwap"], [5, "beforeDonate"], [4, "afterDonate"],
  [3, "beforeSwapReturnDelta"], [2, "afterSwapReturnDelta"], [1, "afterAddLiquidityReturnDelta"], [0, "afterRemoveLiquidityReturnDelta"],
];
export const flagsOf = (f: number) => FLAG_NAMES.filter(([b]) => (f >> b) & 1).map(([, n]) => n);

export type Scan = {
  chain: ChainId; hook: `0x${string}`; name?: string; blurb?: string; listedUpgradeable?: boolean;
  tier: number; flags: string[]; liquidityCallbacks: boolean; returnDelta: boolean; delegatecall: boolean;
  proxy: boolean; hasOwner: boolean; owner: `0x${string}`; upgradeable: boolean; noCode: boolean; codeSize: bigint;
};

const INSPECTOR_AT = "0x000000000000000000000000000000000000ea5e" as const;

/** Inspect a hook's code on ANY chain: the inspector's bytecode is injected with an eth_call state override, so nothing is deployed there. */
export async function scan(chain: "unichain" | "ethereum", hook: `0x${string}`): Promise<Scan> {
  const c = createPublicClient({ transport: http(CHAINS[chain].rpc) });
  const ins = await c.readContract({
    address: INSPECTOR_AT, abi: inspectorAbi, functionName: "inspect", args: [hook],
    stateOverride: [{ address: INSPECTOR_AT, code: INSPECTOR_CODE as `0x${string}` }],
  });
  const names = (await import("./hooknames.json")).default as Record<string, Record<string, { n: string; d: string; u: boolean }>>;
  const listed = names[chain]?.[hook.toLowerCase()];
  return {
    chain, hook, name: listed?.n, blurb: listed?.d, listedUpgradeable: listed?.u, tier: Number(ins.tier), flags: flagsOf(Number(ins.flags)),
    liquidityCallbacks: ins.liquidityCallbacks, returnDelta: ins.returnDelta, delegatecall: ins.delegatecallOp,
    proxy: ins.eip1967Slot || ins.eip1967Beacon || ins.eip1167Clone || ins.eip7702Delegated,
    hasOwner: ins.hasOwner, owner: ins.owner, upgradeable: ins.upgradeable, noCode: ins.noCode, codeSize: ins.codeSize,
  };
}
