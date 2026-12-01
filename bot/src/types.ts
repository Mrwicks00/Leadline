export interface PoolKey {
  currency0: `0x${string}`;
  currency1: `0x${string}`;
  fee: number;
  tickSpacing: number;
  hooks: `0x${string}`;
}

/** One pool the curator may put money into (it must also be on the owner's allowlist in the vault). */
export interface Target {
  name: string;
  key: PoolKey;
  tickLower: number;
  tickUpper: number;
  liquidity: string; // uint128 as decimal string
  hookData?: `0x${string}`;
}

export interface Config {
  vault: `0x${string}`;
  registry: `0x${string}`;
  targets: Target[];
  /** milliseconds between ticks (loop mode) */
  intervalMs: number;
  /** re-probe a position when its last probe is older than this share of the vault's probeMaxAge (0..1) */
  probeAtFraction: number;
  /** exit positions that are quarantined (the curator may; the owner may too) */
  autoExitQuarantined: boolean;
}

export interface StoredVerdict {
  verdict: number;
  tier: number;
  decreaseVerdict: number;
  burnVerdict: number;
  haircutBps: number;
  blockNumber: bigint;
  timestamp: bigint;
  upgradeable: boolean;
  hook: `0x${string}`;
  hookCodeHash: `0x${string}`;
}

export interface PositionView {
  index: number;
  poolId: `0x${string}`;
  tokenId: bigint;
  liquidity: bigint;
  lastProbeBlock: bigint;
  quarantined: boolean;
  earmarked: bigint;
}

/** Everything the bot needs from the chain. A mock implements it in tests; `viemChain` implements it for real. */
export interface Chain {
  blockNumber(): Promise<bigint>;
  poolId(key: PoolKey): `0x${string}`;
  latest(id: `0x${string}`, atBlock?: bigint): Promise<{ verdict: number; rec: StoredVerdict }>;
  recordCanonical(key: PoolKey): Promise<{ hash: `0x${string}`; block?: bigint }>;
  approvedPool(id: `0x${string}`): Promise<boolean>;
  probeMaxAge(): Promise<bigint>;
  positions(): Promise<PositionView[]>;
  /** eth_call of vault.enter as the curator: returns null if it would succeed, else the decoded revert (name + args). */
  simulateEnter(t: Target): Promise<null | { name: string; args: readonly unknown[] }>;
  enter(t: Target): Promise<{ hash: `0x${string}` }>;
  probe(index: number): Promise<{ hash: `0x${string}`; verdict?: number }>;
  exit(index: number): Promise<{ hash: `0x${string}` }>;
}

export type Logger = (line: string) => void;
