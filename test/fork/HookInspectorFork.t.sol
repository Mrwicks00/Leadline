// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test, console2} from "forge-std/Test.sol";
import {HookInspector} from "../../src/inspector/HookInspector.sol";
import {Inspection} from "../../src/types/Inspection.sol";

/// @notice Scan cost on real, near-limit contracts deployed on Unichain Sepolia.
contract HookInspectorForkTest is Test {
    function test_scanGas_realLargeContracts() public {
        uint256 blockNo = vm.envOr("FORK_BLOCK", uint256(68_304_454));
        string memory rpc = vm.envOr("UNICHAIN_SEPOLIA_RPC", string("https://sepolia.unichain.org"));
        if (blockNo == 0) vm.createSelectFork(rpc);
        else vm.createSelectFork(rpc, blockNo);
        HookInspector insp = new HookInspector();
        address[2] memory targets =
            [0x00B036B58a818B1BC34d502D3fE730Db729e62AC, 0xf969Aee60879C54bAAed9F3eD26147Db216Fd664];
        string[2] memory names = ["PoolManager", "PositionManager"];
        for (uint256 i; i < 2; i++) {
            uint256 g0 = gasleft();
            Inspection memory r = insp.inspectAndCache(targets[i]);
            uint256 first = g0 - gasleft();
            g0 = gasleft();
            insp.inspect(targets[i]);
            uint256 cached = g0 - gasleft();
            console2.log(names[i], r.codeSize);
            console2.log("  first scan+store / cached", first, cached);
            console2.log("  delegatecall / 1967 / owner", r.delegatecallOp, r.eip1967Slot, r.hasOwner);
            assertGt(r.codeSize, 20_000);
            assertLt(first, 2_500_000, "one-time scan bounded on real code");
            assertLt(cached, 100_000, "cached inspection cheap");
        }
    }
}
