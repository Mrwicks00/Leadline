import {
  createPublicClient,
  createWalletClient,
  decodeErrorResult,
  encodeAbiParameters,
  http,
  keccak256,
  type Account,
  type PublicClient,
  type WalletClient,
} from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { registryAbi, vaultAbi } from "./abi.js";
import type { Chain, Config, PoolKey, PositionView, StoredVerdict, Target } from "./types.js";

const keyTuple = [
  {
    type: "tuple",
    components: [
      { name: "currency0", type: "address" },
      { name: "currency1", type: "address" },
      { name: "fee", type: "uint24" },
      { name: "tickSpacing", type: "int24" },
      { name: "hooks", type: "address" },
    ],
  },
] as const;

export function poolIdOf(key: PoolKey): `0x${string}` {
  return keccak256(encodeAbiParameters(keyTuple, [key]));
}

/** The real thing: viem against any RPC (anvil fork or Unichain Sepolia). `privateKey` is the CURATOR key. */
export function viemChain(rpcUrl: string, privateKey: `0x${string}`, cfg: Config): Chain & { account: Account } {
  const account = privateKeyToAccount(privateKey);
  const pub: PublicClient = createPublicClient({ transport: http(rpcUrl) });
  const wallet: WalletClient = createWalletClient({ account, transport: http(rpcUrl) });
  const vault = { address: cfg.vault, abi: vaultAbi } as const;
  const registry = { address: cfg.registry, abi: registryAbi } as const;

  const send = async (req: Parameters<WalletClient["writeContract"]>[0]) => {
    // a rehearsal is heavy (millions of gas): estimate, then add headroom (the contracts also revert loudly if short)
    const est = await pub.estimateContractGas({ ...(req as object), account } as never);
    const hash = await wallet.writeContract({ ...req, gas: (est * 13n) / 10n, chain: undefined } as never);
    const receipt = await pub.waitForTransactionReceipt({ hash });
    if (receipt.status !== "success") throw new Error(`transaction ${hash} reverted`);
    lastBlock = receipt.blockNumber;
    return hash;
  };
  let lastBlock = 0n;
  const args = (t: Target) =>
    [t.key, t.tickLower, t.tickUpper, BigInt(t.liquidity), t.hookData ?? "0x"] as const;

  return {
    account,
    blockNumber: () => pub.getBlockNumber(),
    poolId: poolIdOf,
    async latest(id, atBlock) {
      const [verdict, rec] = (await pub.readContract({ ...registry, functionName: "latest", args: [id], ...(atBlock ? { blockNumber: atBlock } : {}) })) as unknown as [number, StoredVerdict];
      return { verdict: Number(verdict), rec: { ...rec, tier: Number(rec.tier), decreaseVerdict: Number(rec.decreaseVerdict), burnVerdict: Number(rec.burnVerdict), haircutBps: Number(rec.haircutBps) } };
    },
    async recordCanonical(key) {
      const hash = await send({ ...registry, functionName: "recordCanonical", args: [key] } as never);
      return { hash, block: lastBlock };
    },
    approvedPool: (id) => pub.readContract({ ...vault, functionName: "approvedPool", args: [id] }) as Promise<boolean>,
    probeMaxAge: () => pub.readContract({ ...vault, functionName: "probeMaxAge" }) as Promise<bigint>,
    async positions() {
      const n = Number(await pub.readContract({ ...vault, functionName: "positionCount" }));
      const out: PositionView[] = [];
      for (let i = 0; i < n; i++) {
        const p = (await pub.readContract({ ...vault, functionName: "positionAt", args: [BigInt(i)] })) as readonly [`0x${string}`, bigint, bigint, bigint, bigint, bigint, boolean, bigint];
        out.push({ index: i, poolId: p[0], tokenId: p[1], liquidity: p[2], lastProbeBlock: p[5], quarantined: p[6], earmarked: p[7] });
      }
      return out;
    },
    async simulateEnter(t) {
      try {
        await pub.simulateContract({ ...vault, functionName: "enter", args: args(t), account });
        return null;
      } catch (e) {
        const data = findRevertData(e);
        if (data) {
          try {
            const d = decodeErrorResult({ abi: vaultAbi, data });
            return { name: d.errorName, args: (d.args ?? []) as readonly unknown[] };
          } catch {
            return { name: `revert ${data.slice(0, 10)}`, args: [] };
          }
        }
        return { name: (e as Error).message.split("\n")[0] ?? "simulation failed", args: [] };
      }
    },
    async enter(t) {
      return { hash: await send({ ...vault, functionName: "enter", args: args(t) } as never) };
    },
    async probe(index) {
      return { hash: await send({ ...vault, functionName: "probe", args: [BigInt(index)] } as never) };
    },
    async exit(index) {
      return { hash: await send({ ...vault, functionName: "exit", args: [BigInt(index)] } as never) };
    },
  };
}

/** viem nests the raw revert data a few levels down; find it. */
function findRevertData(e: unknown): `0x${string}` | undefined {
  let cur: any = e;
  for (let i = 0; i < 8 && cur; i++) {
    if (typeof cur.data === "string" && cur.data.startsWith("0x") && cur.data.length >= 10) return cur.data;
    if (cur.data && typeof cur.data.data === "string") return cur.data.data;
    cur = cur.cause;
  }
  return undefined;
}
