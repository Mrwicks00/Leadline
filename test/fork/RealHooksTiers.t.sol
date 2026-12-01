// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Test, console2} from "forge-std/Test.sol";
import {HookInspector} from "../../src/inspector/HookInspector.sol";
import {Inspection, Tier} from "../../src/types/Inspection.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {ExitSimulator} from "../../src/simulator/ExitSimulator.sol";
import {VerdictRegistry} from "../../src/registry/VerdictRegistry.sol";
import {RegistryVerdict, StoredVerdict} from "../../src/types/Record.sol";
import {ForkToken} from "./ForkBase.sol";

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
        vm.createSelectFork(_rpc(), vm.envOr("ETH_BLOCK", uint256(0)));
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

    // ================================================================ task 13: full rehearsal of real hook code
    // Ethereum mainnet by default; CHAIN=unichain selects Unichain mainnet (chain 130) and its sample file.
    IPoolManager PM = IPoolManager(0x000000000004444c5dc75cB358380D2e3dE08A90);
    IPositionManager POSM = IPositionManager(0xbD216513d74C8cf14cf4747E6AaA6420FF64ee9e);
    bytes4 lastInitErr;
    string sample = "test/data/real_hooks_ethereum_sample.json";
    uint160 constant SQRT_1_1 = 79228162514264337593543950336;

    /// @dev Real hook CODE on Ethereum mainnet, a FRESH pool of two test tokens initialised against it (real pools can't
    /// be enumerated on a public RPC). Prints one line per hook: tier, whether a pool could be initialised, verdict.
    function test_rehearseRealHooks() public {
        if (!vm.envOr("REAL_HOOKS", false)) vm.skip(true);
        vm.createSelectFork(_rpc(), vm.envOr("ETH_BLOCK", uint256(0)));
        if (keccak256(bytes(vm.envOr("CHAIN", string("ethereum")))) == keccak256("unichain")) {
            PM = IPoolManager(0x1F98400000000000000000000000000000000004);
            POSM = IPositionManager(0x4529A01c7A0410167c5740C487A8DE60232617bf);
            sample = "test/data/real_hooks_unichain_sample.json";
        }
        HookInspector insp = new HookInspector();
        ExitSimulator sim = new ExitSimulator(PM, POSM, 3_000_000);
        VerdictRegistry reg = new VerdictRegistry(sim, insp, 30, 1, 50);
        Row[] memory rows = abi.decode(vm.parseJson(vm.readFile(sample)), (Row[]));
        ForkToken a = new ForkToken("A");
        ForkToken b = new ForkToken("B");
        (address lo, address hi) = address(a) < address(b) ? (address(a), address(b)) : (address(b), address(a));
        uint256 maxHooks = vm.envOr("MAX_HOOKS", uint256(200));
        uint256 done;
        for (uint256 i; i < rows.length && done < maxHooks; i++) {
            Row memory r = rows[i];
            Inspection memory x = insp.inspect(r.a);
            if (!x.liquidityCallbacks) continue; // T0: nothing to rehearse
            done++;
            _one(reg, r, x, lo, hi);
        }
        console2.log("rehearsed", done);
    }

    function _one(VerdictRegistry reg, Row memory r, Inspection memory x, address lo, address hi) internal {
        string memory head = string.concat(
            "REAL ", vm.toString(r.a), " | ", r.n, " | flags=", vm.toString(uint256(x.flags)), " | tier=T", vm.toString(uint256(x.tier))
        );
        PoolKey memory k = PoolKey(Currency.wrap(lo), Currency.wrap(hi), 3000, 60, IHooks(r.a));
        bool ok = _init(k);
        if (!ok) {
            k.fee = 0x800000; // dynamic fee
            ok = _init(k);
        }
        if (!ok) {
            k.fee = 3000;
            k.tickSpacing = 1;
            ok = _init(k);
        }
        if (!ok) {
            console2.log(string.concat(head, " | INIT_FAILED (hook rejects a plain test pool) err=", vm.toString(lastInitErr)));
            return;
        }
        try reg.recordCanonical(k) returns (RegistryVerdict v) {
            (, StoredVerdict memory rec) = reg.latest(PoolIdLibrary.toId(k));
            console2.log(
                string.concat(
                    head, " | verdict=", vm.toString(uint256(v)), " | haircutBps=", vm.toString(uint256(rec.haircutBps)),
                    " | dec=", vm.toString(uint256(rec.decreaseVerdict)), " burn=", vm.toString(uint256(rec.burnVerdict))
                )
            );
        } catch (bytes memory e) {
            console2.log(string.concat(head, " | RECORD_REVERTED ", vm.toString(bytes4(e))));
        }
    }

    /// @dev Unichain mainnet (CHAIN=unichain) uses MAINNET_RPC from .env (chain 130); Ethereum uses ETH_RPC or a public node.
    function _rpc() internal view returns (string memory) {
        if (keccak256(bytes(vm.envOr("CHAIN", string("ethereum")))) == keccak256("unichain")) return vm.envString("MAINNET_RPC");
        return vm.envOr("ETH_RPC", string("https://ethereum-rpc.publicnode.com"));
    }

    function _init(PoolKey memory k) internal returns (bool) {
        try PM.initialize(k, SQRT_1_1) {
            return true;
        } catch (bytes memory e) {
            lastInitErr = e.length >= 4 ? bytes4(e) : bytes4(0);
            return false;
        }
    }

    function _id(PoolKey memory k) internal pure returns (PoolId) {
        return PoolIdLibrary.toId(k);
    }
}
