// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {ExitSimulator} from "../simulator/ExitSimulator.sol";
import {HookInspector} from "../inspector/HookInspector.sol";
import {ExitReport, Verdict} from "../types/ExitReport.sol";
import {Inspection, Tier} from "../types/Inspection.sol";
import {RegistryVerdict, StoredVerdict} from "../types/Record.sol";

/// @title VerdictRegistry
/// @notice Public record of the latest exit rehearsal + inspector tier per pool. A PUBLIC SIGNAL and a cheap
/// pre-check for bots, frontends and the Revert adapter. It is NOT the vault's defence: the vault re-rehearses
/// as itself in the same transaction as every move. A registry verdict is a statement about NOW for the
/// simulator as the actor: a hook that recognises the simulator (H2) can be honest here and charge others.
///
/// - Permissionless: anyone can record. Records are keyed by (poolId, paramsHash), so recording with friendlier
///   amounts/hookData cannot overwrite the canonical verdict (poisoning). `latest(poolId)` reads the canonical
///   record only: full-range, empty hookData, CANONICAL_LIQUIDITY.
/// - Freshness: a record older than `maxAge` blocks reads as UNVERIFIED. No codehash/impl re-check (it cannot see
///   proxy upgrades: H5); upgrades are caught by the inspector's bytecode scan at record time.
/// - No owner, no admin: configuration is immutable.
contract VerdictRegistry {
    using PoolIdLibrary for PoolKey;

    uint128 public constant CANONICAL_LIQUIDITY = 1e18;

    ExitSimulator public immutable simulator;
    HookInspector public immutable inspector;
    /// @notice Blocks a record stays fresh by default.
    uint64 public immutable defaultMaxAge;
    /// @notice Haircut tolerance (bps beyond rounding) used to classify each exit report.
    uint256 public immutable toleranceBps;
    /// @notice Cap used for tier T2 (return-delta / admin powers): admitted only if the measured haircut is within.
    uint256 public immutable t2CapBps;

    mapping(PoolId => mapping(bytes32 paramsHash => StoredVerdict)) private _records;
    mapping(PoolId => bytes32) public canonicalHashOf;

    error Reentrancy();
    error ZeroAddress();
    error InvalidConfig();

    event Recorded(
        PoolId indexed poolId,
        bytes32 indexed paramsHash,
        address indexed hook,
        RegistryVerdict verdict,
        Tier tier,
        uint16 haircutBps,
        bool canonical,
        address recorder
    );
    /// @dev Full measurements for indexers and the frontend.
    event ReportsPublished(PoolId indexed poolId, bytes32 indexed paramsHash, ExitReport decrease, ExitReport burn);

    bytes32 internal constant GUARD_SLOT = keccak256("leadline.registry.guard");

    constructor(
        ExitSimulator _simulator,
        HookInspector _inspector,
        uint64 _defaultMaxAge,
        uint256 _toleranceBps,
        uint256 _t2CapBps
    ) {
        if (address(_simulator) == address(0) || address(_inspector) == address(0)) revert ZeroAddress();
        if (_defaultMaxAge == 0 || _toleranceBps > 10_000 || _t2CapBps > 10_000) revert InvalidConfig();
        simulator = _simulator;
        inspector = _inspector;
        defaultMaxAge = _defaultMaxAge;
        toleranceBps = _toleranceBps;
        t2CapBps = _t2CapBps;
    }

    modifier nonReentrant() {
        bytes32 slot = GUARD_SLOT;
        uint256 locked;
        assembly {
            locked := tload(slot)
        }
        if (locked != 0) revert Reentrancy();
        assembly {
            tstore(slot, 1)
        }
        _;
        assembly {
            tstore(slot, 0)
        }
    }

    // ---------------------------------------------------------------- write
    /// @notice Record the canonical rehearsal for `key` (full range, empty hookData).
    function recordCanonical(PoolKey calldata key) external nonReentrant returns (RegistryVerdict) {
        return _record(canonicalParams(key));
    }

    /// @notice Record a rehearsal with caller-chosen parameters. Stored under its own `paramsHash`; becomes the
    /// canonical record only if the parameters equal `canonicalParams(key)`.
    function record(ExitSimulator.RehearseParams calldata p) external nonReentrant returns (RegistryVerdict) {
        return _record(p);
    }

    function _record(ExitSimulator.RehearseParams memory p) private returns (RegistryVerdict v) {
        (ExitReport memory dec, ExitReport memory burn) = simulator.rehearseBoth(p);
        Verdict dv = simulator.classify(dec, toleranceBps);
        Verdict bv = simulator.classify(burn, toleranceBps);
        Inspection memory ins = inspector.inspectAndCache(address(p.key.hooks));

        uint256 bps = dec.haircutBps > burn.haircutBps ? dec.haircutBps : burn.haircutBps;
        if (bps > 10_000) bps = 10_000;
        v = combine(dv, bv, inspector.admits(ins.tier, bps, t2CapBps));

        PoolId id = p.key.toId();
        bytes32 h = paramsHash(p);
        _records[id][h] = StoredVerdict({
            verdict: v,
            tier: ins.tier,
            decreaseVerdict: dv,
            burnVerdict: bv,
            haircutBps: uint16(bps),
            blockNumber: uint64(block.number),
            timestamp: uint64(block.timestamp),
            upgradeable: ins.upgradeable,
            hook: address(p.key.hooks),
            hookCodeHash: ins.codeHash
        });
        bool canonical = h == paramsHash(canonicalParams(p.key));
        if (canonical) canonicalHashOf[id] = h;

        emit Recorded(id, h, address(p.key.hooks), v, ins.tier, uint16(bps), canonical, msg.sender);
        emit ReportsPublished(id, h, dec, burn);
    }

    // ---------------------------------------------------------------- read
    /// @notice Canonical verdict with the default freshness window. UNVERIFIED if never recorded or stale.
    function latest(PoolId id) external view returns (RegistryVerdict verdict, StoredVerdict memory rec) {
        return verdictOf(id, canonicalHashOf[id], defaultMaxAge);
    }

    /// @notice Canonical verdict with the caller's own freshness window (`maxAge` blocks; 0 = same block only).
    function latest(PoolId id, uint64 maxAge) external view returns (RegistryVerdict verdict, StoredVerdict memory rec) {
        return verdictOf(id, canonicalHashOf[id], maxAge);
    }

    /// @notice Verdict recorded for specific rehearsal parameters.
    function verdictOf(PoolId id, bytes32 hash, uint64 maxAge)
        public
        view
        returns (RegistryVerdict verdict, StoredVerdict memory rec)
    {
        rec = _records[id][hash];
        if (rec.blockNumber == 0 || block.number - rec.blockNumber > maxAge) return (RegistryVerdict.UNVERIFIED, rec);
        return (rec.verdict, rec);
    }

    // ---------------------------------------------------------------- pure helpers
    /// @notice Worst rehearsal verdict across the two exit paths, then the tier gate.
    /// Severity: BLOCK_ADD > BLOCK_FAILED > BLOCK_LOCK > BLOCK_FEE. If both rehearsals PASS but the inspector does
    /// not admit the tier, the verdict is BLOCK_RISK.
    function combine(Verdict decrease, Verdict burn, bool tierAdmitted) public pure returns (RegistryVerdict) {
        uint256 a = _severity(decrease);
        uint256 b = _severity(burn);
        uint256 worst = a > b ? a : b;
        if (worst == 0) return tierAdmitted ? RegistryVerdict.PASS : RegistryVerdict.BLOCK_RISK;
        Verdict w = a > b ? decrease : burn;
        if (w == Verdict.BLOCK_ADD) return RegistryVerdict.BLOCK_ADD;
        if (w == Verdict.BLOCK_FAILED) return RegistryVerdict.BLOCK_FAILED;
        if (w == Verdict.BLOCK_LOCK) return RegistryVerdict.BLOCK_LOCK;
        return RegistryVerdict.BLOCK_FEE;
    }

    function _severity(Verdict v) private pure returns (uint256) {
        if (v == Verdict.PASS) return 0;
        if (v == Verdict.BLOCK_FEE) return 1;
        if (v == Verdict.BLOCK_LOCK) return 2;
        if (v == Verdict.BLOCK_FAILED) return 3;
        return 4; // BLOCK_ADD
    }

    /// @notice The canonical rehearsal: full usable range for the pool's tick spacing, empty hookData.
    function canonicalParams(PoolKey memory key) public pure returns (ExitSimulator.RehearseParams memory p) {
        p.key = key;
        p.tickLower = TickMath.minUsableTick(key.tickSpacing);
        p.tickUpper = TickMath.maxUsableTick(key.tickSpacing);
        p.liquidity = CANONICAL_LIQUIDITY;
    }

    /// @notice Identifies the rehearsal parameters (not the pool: records are already per pool).
    function paramsHash(ExitSimulator.RehearseParams memory p) public pure returns (bytes32) {
        return keccak256(abi.encode(p.tickLower, p.tickUpper, p.liquidity, keccak256(p.hookData)));
    }
}
