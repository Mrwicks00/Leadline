import { parseAbi } from "viem";

/** Registry: public verdicts. `latest(id)` reads the worst of the four standard shapes (UNVERIFIED if any is missing or stale). */
export const registryAbi = parseAbi([
  "function recordCanonical((address currency0, address currency1, uint24 fee, int24 tickSpacing, address hooks) key) returns (uint8)",
  "function latest(bytes32 id) view returns (uint8 verdict, (uint8 verdict, uint8 tier, uint8 decreaseVerdict, uint8 burnVerdict, uint16 haircutBps, uint64 blockNumber, uint64 timestamp, bool upgradeable, address hook, bytes32 hookCodeHash) rec)",
]);

export const vaultAbi = parseAbi([
  "function curator() view returns (address)",
  "function probeMaxAge() view returns (uint256)",
  "function approvedPool(bytes32 id) view returns (bool)",
  "function positionCount() view returns (uint256)",
  "function positionAt(uint256 i) view returns (bytes32 poolId, uint256 tokenId, uint128 liquidity, uint256 book0, uint256 book1, uint64 lastProbeBlock, bool quarantined, uint128 earmarked)",
  "function enter((address currency0, address currency1, uint24 fee, int24 tickSpacing, address hooks) key, int24 tickLower, int24 tickUpper, uint128 liquidity, bytes hookData) returns (uint256 index)",
  "function probe(uint256 index) returns (uint8)",
  "function exit(uint256 index) returns (uint256 out0, uint256 out1)",
  // errors, so a refused move is shown by name
  "error NotCurator()",
  "error NotOwner()",
  "error WrongPair()",
  "error TooManyPositions()",
  "error RateLimited(uint256 nextBlock)",
  "error ExitUnsafe(uint8 verdict)",
  "error TierNotAdmitted(uint8 tier)",
  "error CapExceeded(uint256 tokenIndex)",
  "error PoolNotApproved(bytes32 poolId)",
  "error Quarantined(uint256 index)",
  "error ProbeStale(uint256 index)",
  "error InsufficientGas(uint256 have, uint256 need)",
  "error Slippage()",
]);

export const REGISTRY_VERDICT = ["UNVERIFIED", "PASS", "BLOCK_FEE", "BLOCK_LOCK", "BLOCK_ADD", "BLOCK_RISK", "BLOCK_FAILED"] as const;
export const REHEARSAL_VERDICT = ["PASS", "BLOCK_FEE", "BLOCK_LOCK", "BLOCK_ADD", "BLOCK_FAILED"] as const;
export const TIER = ["T0", "T1", "T2", "T3"] as const;
