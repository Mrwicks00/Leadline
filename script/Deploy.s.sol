// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {HookMiner} from "@uniswap/v4-periphery/test/shared/HookMiner.sol";
import {ERC20} from "solmate/src/tokens/ERC20.sol";

import {ExitSimulator} from "../src/simulator/ExitSimulator.sol";
import {ExitMath} from "../src/simulator/ExitMath.sol";
import {HookInspector} from "../src/inspector/HookInspector.sol";
import {VerdictRegistry} from "../src/registry/VerdictRegistry.sol";
import {RevertFeeQuoterAdapter} from "../src/adapters/RevertFeeQuoterAdapter.sol";
import {LeadlineVaultHook} from "../src/vault/LeadlineVaultHook.sol";
import {NormalHook} from "../test/mocks/hooks/NormalHook.sol";
import {ExitFeeHook} from "../test/mocks/hooks/ExitFeeHook.sol";
import {ExitLockHook} from "../test/mocks/hooks/ExitLockHook.sol";
import {H9_AdminFlip} from "../test/mocks/hooks/hostile/H9_AdminFlip.sol";
import {ForkToken} from "../test/fork/ForkBase.sol";

/// @notice Unichain Sepolia deployment of the whole Leadline system plus the demo hooks, tokens and pools.
///   forge script script/Deploy.s.sol --rpc-url $UNICHAIN_SEPOLIA_RPC --broadcast        (live)
///   anvil --fork-url $UNICHAIN_SEPOLIA_RPC ; forge script ... --rpc-url http://127.0.0.1:8545 --broadcast   (dry run on a fork)
/// Env: PRIVATE_KEY (deployer; also the vault's curator and owner unless OWNER / CURATOR are set). Never commit it.
contract Deploy is Script {
    using PoolIdLibrary for PoolKey;

    address constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    IPoolManager constant PM = IPoolManager(0x00B036B58a818B1BC34d502D3fE730Db729e62AC);
    IPositionManager constant POSM = IPositionManager(0xf969Aee60879C54bAAed9F3eD26147Db216Fd664);
    uint160 constant SQRT_PRICE_1_1 = 79228162514264337593543950336;

    uint160 constant VAULT_FLAGS =
        Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG;
    uint160 constant FLAGS_NORMAL = Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG;
    uint160 constant FLAGS_FEE = Hooks.AFTER_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_RETURNS_DELTA_FLAG;
    uint160 constant FLAGS_LOCK = Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG;

    uint64 constant REGISTRY_WINDOW = 30; // blocks a verdict stays fresh (L7: short)
    uint256 constant SEED = 100e18;

    struct Out {
        address deployer;
        address tokenA;
        address tokenB;
        address simulator;
        address inspector;
        address exitMath;
        address registry;
        address adapter;
        address vault;
        address hookNormal;
        address hookFee;
        address hookLock;
        address hookAdminFlip;
    }

    function run() external {
        string memory raw = vm.envString("PRIVATE_KEY"); // accepts the key with or without the 0x prefix
        uint256 pk = vm.parseUint(bytes(raw).length == 64 ? string.concat("0x", raw) : raw);
        address deployer = vm.addr(pk);
        address owner = vm.envOr("OWNER", deployer);
        address curator = vm.envOr("CURATOR", deployer);
        require(block.chainid == 1301, "run against Unichain Sepolia (or a fork of it)");
        Out memory o;
        o.deployer = deployer;

        vm.startBroadcast(pk);

        // tokens (open-mint test tokens; clearly demo-only)
        ForkToken a = new ForkToken("LLA");
        ForkToken b = new ForkToken("LLB");
        (o.tokenA, o.tokenB) = address(a) < address(b) ? (address(a), address(b)) : (address(b), address(a));
        ForkToken(o.tokenA).mint(deployer, 1e27);
        ForkToken(o.tokenB).mint(deployer, 1e27);

        // core
        o.simulator = address(new ExitSimulator(PM, POSM, 3_000_000));
        o.inspector = address(new HookInspector());
        o.exitMath = address(new ExitMath());
        o.registry = address(new VerdictRegistry(ExitSimulator(o.simulator), HookInspector(o.inspector), REGISTRY_WINDOW, 1, 50));
        o.adapter = address(new RevertFeeQuoterAdapter(POSM, VerdictRegistry(o.registry), REGISTRY_WINDOW));

        // vault hook at a mined address
        LeadlineVaultHook.Config memory c = LeadlineVaultHook.Config({
            poolManager: PM,
            positionManager: POSM,
            inspector: HookInspector(o.inspector),
            exitMath: ExitMath(o.exitMath),
            currency0: Currency.wrap(o.tokenA),
            currency1: Currency.wrap(o.tokenB),
            owner: owner,
            curator: curator,
            maxGasPerPhase: 2_000_000,
            toleranceBps: 1,
            t2CapBps: 50,
            maxPositionBps: 2500,
            firstTrancheBps: 2000,
            probationBlocks: 100,
            probeMaxAge: 300,
            slippageBps: 10,
            minBlocksBetweenEntries: 2,
            name: "Leadline Vault LLA/LLB",
            symbol: "LLV"
        });
        o.vault = _deploy(type(LeadlineVaultHook).creationCode, abi.encode(c), VAULT_FLAGS);

        // demo hooks: honest, exit-fee, exit-lock, and an honest-looking hook whose owner can flip a fee on later
        o.hookNormal = _deploy(type(NormalHook).creationCode, abi.encode(PM), FLAGS_NORMAL);
        o.hookFee = _deploy(type(ExitFeeHook).creationCode, abi.encode(PM, uint256(500)), FLAGS_FEE);
        o.hookLock = _deploy(type(ExitLockHook).creationCode, abi.encode(PM, type(uint256).max), FLAGS_LOCK);
        o.hookAdminFlip = _deploy(type(H9_AdminFlip).creationCode, abi.encode(PM, deployer), FLAGS_FEE);

        // pools: the vault's own pool, and one pool per demo hook (price 1:1)
        _init(o.vault, o);
        _init(o.hookNormal, o);
        _init(o.hookFee, o);
        _init(o.hookLock, o);
        _init(o.hookAdminFlip, o);

        // the owner (= deployer by default) allows the demo pools; the curator can only choose amounts/timing inside them
        if (owner == deployer) {
            LeadlineVaultHook v = LeadlineVaultHook(payable(o.vault));
            v.setPoolApproved(_id(o.hookNormal, o), true);
            v.setPoolApproved(_id(o.hookFee, o), true);
            v.setPoolApproved(_id(o.hookLock, o), true);
            v.setPoolApproved(_id(o.hookAdminFlip, o), true);
            // seed the vault so there is something to move
            ERC20(o.tokenA).approve(o.vault, type(uint256).max);
            ERC20(o.tokenB).approve(o.vault, type(uint256).max);
            v.deposit(0, SEED, SEED, deployer);
        }
        vm.stopBroadcast();

        _record(o);
        console2.log("vault", o.vault);
        console2.log("registry", o.registry);
    }

    function _deploy(bytes memory creation, bytes memory args, uint160 flags) internal returns (address hook) {
        (address expected, bytes32 salt) = HookMiner.find(CREATE2_DEPLOYER, flags, creation, args);
        // the deterministic deployer takes `salt ++ initcode`; as a broadcast call it is a normal transaction from us
        (bool ok,) = CREATE2_DEPLOYER.call(abi.encodePacked(salt, creation, args));
        require(ok && expected.code.length > 0, "hook deploy failed");
        hook = expected;
    }

    function _key(address hook, Out memory o) internal pure returns (PoolKey memory) {
        return PoolKey(Currency.wrap(o.tokenA), Currency.wrap(o.tokenB), 3000, 60, IHooks(hook));
    }

    function _id(address hook, Out memory o) internal pure returns (PoolId) {
        return _key(hook, o).toId();
    }

    function _init(address hook, Out memory o) internal {
        PM.initialize(_key(hook, o), SQRT_PRICE_1_1);
    }

    function _record(Out memory o) internal {
        string memory k = "leadline";
        vm.serializeAddress(k, "deployer", o.deployer);
        vm.serializeAddress(k, "tokenA", o.tokenA);
        vm.serializeAddress(k, "tokenB", o.tokenB);
        vm.serializeAddress(k, "ExitSimulator", o.simulator);
        vm.serializeAddress(k, "HookInspector", o.inspector);
        vm.serializeAddress(k, "ExitMath", o.exitMath);
        vm.serializeAddress(k, "VerdictRegistry", o.registry);
        vm.serializeAddress(k, "RevertFeeQuoterAdapter", o.adapter);
        vm.serializeAddress(k, "LeadlineVaultHook", o.vault);
        vm.serializeAddress(k, "hookNormal", o.hookNormal);
        vm.serializeAddress(k, "hookExitFee500bps", o.hookFee);
        vm.serializeAddress(k, "hookExitLock", o.hookLock);
        string memory json = vm.serializeAddress(k, "hookAdminFlip", o.hookAdminFlip);
        vm.writeJson(json, vm.envOr("DEPLOY_JSON", string("deployments/unichain-sepolia.json")), ".leadline");
    }
}
