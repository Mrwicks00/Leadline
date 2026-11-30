// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test, console2} from "forge-std/Test.sol";
import {HookInspector} from "../../src/inspector/HookInspector.sol";
import {Inspection, Tier} from "../../src/types/Inspection.sol";

/// @notice L9 (task 37) MEASUREMENT, not part of the normal suite: run with `REAL_HOOKS=1`.
/// Runs the inspector on a sample of real Ethereum-mainnet hooks from Uniswap/hooklist (metadata `upgradeable` is the
/// listed ground truth) and prints how many safe hooks are tiered T3 (wrongly blocked as proxies) and how many listed
/// upgradeable hooks are NOT T3 (missed). Results go to docs/REAL_HOOKS.md.
contract RealHooksTiersTest is Test {
    struct Row {
        address a;
        string n;
        bool rd;
        bool upg;
        bool v;
    }

    function test_measureTiers() public {
        if (!vm.envOr("REAL_HOOKS", false)) vm.skip(true);
        vm.createSelectFork(vm.envOr("MAINNET_RPC", string("https://ethereum-rpc.publicnode.com")), vm.envOr("ETH_BLOCK", uint256(0)));
        HookInspector insp = new HookInspector();
        string memory json = vm.readFile("test/data/real_hooks_ethereum_sample.json");
        bytes memory raw = vm.parseJson(json);
        Row[] memory rows = abi.decode(raw, (Row[]));
        uint256[4] memory byTier;
        uint256 safeT3;
        uint256 upgNotT3;
        uint256 noCode;
        for (uint256 i; i < rows.length; i++) {
            Row memory r = rows[i];
            Inspection memory x = insp.inspect(r.a);
            if (x.noCode) {
                noCode++;
                continue;
            }
            byTier[uint256(x.tier)]++;
            string memory line = string.concat(
                vm.toString(r.a), " | ", r.n, " | listedUpgradeable=", r.upg ? "1" : "0", " | tier=T", vm.toString(uint256(x.tier))
            );
            line = string.concat(
                line, " | dc=", x.delegatecallOp ? "1" : "0", " slot=", x.eip1967Slot ? "1" : "0", " beacon=", x.eip1967Beacon ? "1" : "0",
                " clone=", x.eip1167Clone ? "1" : "0", " owner=", x.hasOwner ? "1" : "0", " rd=", x.returnDelta ? "1" : "0"
            );
            if (x.tier == Tier.T3 && !r.upg) {
                safeT3++;
                console2.log("WRONGLY_BLOCKED", line);
            } else if (x.tier != Tier.T3 && r.upg) {
                upgNotT3++;
                console2.log("MISSED_UPGRADEABLE", line);
            } else if (r.rd) {
                console2.log("RETURN_DELTA", line);
            }
        }
        console2.log("sample", rows.length);
        console2.log("noCode", noCode);
        console2.log("T0", byTier[0]);
        console2.log("T1", byTier[1]);
        console2.log("T2", byTier[2]);
        console2.log("T3", byTier[3]);
        console2.log("safeButT3", safeT3);
        console2.log("listedUpgradeableNotT3", upgNotT3);
    }
}
