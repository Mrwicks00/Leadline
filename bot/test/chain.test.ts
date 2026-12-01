import { describe, expect, it } from "vitest";
import { decodeErrorResult } from "viem";
import { vaultAbi } from "../src/abi.js";
import { poolIdOf } from "../src/chain.js";

describe("viem layer", () => {
  it("pool id equals keccak(abi.encode(key)) as computed by cast (= PoolIdLibrary.toId)", () => {
    expect(
      poolIdOf({
        currency0: "0x0000000000000000000000000000000000000001",
        currency1: "0x0000000000000000000000000000000000000002",
        fee: 3000,
        tickSpacing: 60,
        hooks: "0x0000000000000000000000000000000000000003",
      }),
    ).toBe("0x4610916a31248d449668dfc032fd5cac1dfff8b841cb7b4e7d80eeb11507fa40");
  });

  it("decodes the vault's own revert data by name", () => {
    const sel = "0x22bd919a";
    const d = decodeErrorResult({ abi: vaultAbi, data: (sel + "0000000000000000000000000000000000000000000000000000000000000001") as `0x${string}` });
    expect(d.errorName).toBe("ExitUnsafe");
    expect(d.args).toEqual([1]);
  });
});
