// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {ExitSimulator} from "../simulator/ExitSimulator.sol";
import {HookInspector} from "../inspector/HookInspector.sol";
import {ExitReport, Verdict, RehearseParams} from "../types/ExitReport.sol";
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
    using StateLibrary for IPoolManager;

    /// @notice Target size of a standard deposit: the LARGER of the two token amounts is about this many units
    /// (1e18 = one 18-decimal token). Liquidity is sized from the pool's price so amounts always fit (L11).
    uint128 public constant CANONICAL_LIQUIDITY = 1e18;
    uint160 internal constant Q96 = 2 ** 96;
    /// @notice Longest freshness window a registry (or a consumer of `latest(id, maxAge)` through the adapter) may use.
    /// A PASS is a statement about NOW: the window is deliberately short (L7).
    uint64 public constant MAX_WINDOW = 300;
    /// @notice Number of standard shapes every pool is rehearsed in (see `canonicalShapes`). The verdict is the worst.
    uint256 public constant SHAPES = 4;
    uint128 internal constant SMALL_AMOUNT = 1e12;
    uint128 internal constant LARGE_AMOUNT = 1e21;

    ExitSimulator public immutable simulator;
    HookInspector public immutable inspector;
    /// @notice Blocks a record stays fresh by default.
    uint64 public immutable defaultMaxAge;
    /// @notice Haircut tolerance (bps beyond rounding) used to classify each exit report.
    uint256 public immutable toleranceBps;
    /// @notice Cap used for tier T2 (return-delta / admin powers): admitted only if the measured haircut is within.
    uint256 public immutable t2CapBps;

    mapping(PoolId => mapping(bytes32 paramsHash => StoredVerdict)) private _records;
    /// @notice Hash of shape 0 (full range, 1e18, empty hookData), the original canonical record.
    mapping(PoolId => bytes32) public canonicalHashOf;
    /// @dev Latest recorded hash for each standard shape (shape 1 follows the price, so its hash changes).
    mapping(PoolId => mapping(uint256 => bytes32)) private _shapeHash;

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
        if (_defaultMaxAge == 0 || _defaultMaxAge > MAX_WINDOW || _toleranceBps > 10_000 || _t2CapBps > 10_000) revert InvalidConfig();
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
    /// @notice Record ALL standard shapes for `key` (full range, narrow band at the price, small and large size).
    /// Returns the worst verdict. Gas grows with the number of shapes: call with plenty.
    function recordCanonical(PoolKey calldata key) external nonReentrant returns (RegistryVerdict worst) {
        RehearseParams[4] memory shapes = canonicalShapes(key);
        for (uint256 i; i < SHAPES; i++) {
            RegistryVerdict v = _record(shapes[i]);
            if (i == 0 || _rank(v) > _rank(worst)) worst = v;
        }
    }

    /// @notice Record a rehearsal with caller-chosen parameters. Stored under its own `paramsHash`; becomes the
    /// canonical record only if the parameters equal `canonicalParams(key)`.
    function record(RehearseParams calldata p) external nonReentrant returns (RegistryVerdict) {
        return _record(p);
    }

    function _record(RehearseParams memory p) private returns (RegistryVerdict v) {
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
        bool canonical;
        RehearseParams[4] memory shapes = canonicalShapes(p.key);
        for (uint256 i; i < SHAPES; i++) {
            if (h == paramsHash(shapes[i])) {
                _shapeHash[id][i] = h;
                canonical = true;
                if (i == 0) canonicalHashOf[id] = h;
            }
        }

        emit Recorded(id, h, address(p.key.hooks), v, ins.tier, uint16(bps), canonical, msg.sender);
        emit ReportsPublished(id, h, dec, burn);
    }

    // ---------------------------------------------------------------- read
    /// @notice Canonical verdict with the default freshness window. UNVERIFIED if never recorded or stale.
    function latest(PoolId id) external view returns (RegistryVerdict verdict, StoredVerdict memory rec) {
        return _worst(id, defaultMaxAge);
    }

    /// @notice Canonical verdict with the caller's own freshness window (`maxAge` blocks; 0 = same block only).
    function latest(PoolId id, uint64 maxAge) external view returns (RegistryVerdict verdict, StoredVerdict memory rec) {
        return _worst(id, maxAge);
    }

    /// @dev Worst verdict across the standard shapes. If ANY shape is missing or stale the answer is UNVERIFIED: a
    /// pool is only reported safe when every shape was rehearsed recently.
    function _worst(PoolId id, uint64 maxAge) private view returns (RegistryVerdict worst, StoredVerdict memory rec) {
        for (uint256 i; i < SHAPES; i++) {
            (RegistryVerdict v, StoredVerdict memory r) = verdictOf(id, _shapeHash[id][i], maxAge);
            if (v == RegistryVerdict.UNVERIFIED) return (v, r);
            if (i == 0 || _rank(v) > _rank(worst)) {
                worst = v;
                rec = r;
            }
        }
    }

    function _rank(RegistryVerdict v) private pure returns (uint256) {
        if (v == RegistryVerdict.PASS) return 0;
        if (v == RegistryVerdict.BLOCK_FEE) return 1;
        if (v == RegistryVerdict.BLOCK_RISK) return 2;
        if (v == RegistryVerdict.BLOCK_LOCK) return 3;
        if (v == RegistryVerdict.BLOCK_FAILED) return 4;
        return 5; // BLOCK_ADD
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

    /// @notice The canonical rehearsal at the pool's CURRENT price: full usable range, empty hookData, liquidity sized
    /// so the larger token amount is about `CANONICAL_LIQUIDITY` units.
    function canonicalParams(PoolKey memory key) public view returns (RehearseParams memory p) {
        (uint160 sqrtP,,,) = simulator.poolManager().getSlot0(key.toId());
        return canonicalParams(key, sqrtP);
    }

    /// @notice Same, for a given price (pure; `sqrtPriceX96 == 0` = uninitialised, sized as price 1).
    function canonicalParams(PoolKey memory key, uint160 sqrtPriceX96) public pure returns (RehearseParams memory p) {
        p.key = key;
        p.tickLower = TickMath.minUsableTick(key.tickSpacing);
        p.tickUpper = TickMath.maxUsableTick(key.tickSpacing);
        p.liquidity = sizedLiquidity(sqrtPriceX96, p.tickLower, p.tickUpper, CANONICAL_LIQUIDITY);
    }

    /// @notice Liquidity for [tl, tu] at `sqrtPriceX96` whose cost is about `target` units in the larger token and in
    /// proportion in the other (so it never overflows int128 at extreme prices, and never rounds to nothing at the
    /// larger token). Never returns 0.
    function sizedLiquidity(uint160 sqrtPriceX96, int24 tl, int24 tu, uint256 target) public pure returns (uint128 l) {
        uint160 sp = sqrtPriceX96 == 0 ? Q96 : sqrtPriceX96;
        uint256 a0;
        uint256 a1;
        if (sp >= Q96) {
            a1 = target; // price >= 1: token1 is the larger amount per liquidity
            a0 = FullMath.mulDiv(FullMath.mulDiv(target, Q96, sp), Q96, sp);
        } else {
            a0 = target;
            a1 = FullMath.mulDiv(FullMath.mulDiv(target, sp, Q96), sp, Q96);
        }
        l = LiquidityAmounts.getLiquidityForAmounts(sp, TickMath.getSqrtPriceAtTick(tl), TickMath.getSqrtPriceAtTick(tu), a0, a1);
        if (l == 0) l = 1;
    }

    /// @notice The standard shapes: 0 full range 1e18 (= `canonicalParams`); 1 a narrow band (1 spacing either side of the
    /// current price) at 1e18; 2 full range, small size; 3 full range, large size. A hook that charges only some ranges
    /// or sizes is caught if it charges any of these; the worst shape decides. (hookData still can't be enumerated.)
    function canonicalShapes(PoolKey memory key) public view returns (RehearseParams[4] memory s) {
        (uint160 sqrtP, int24 tick,,) = simulator.poolManager().getSlot0(key.toId());
        s[0] = canonicalParams(key, sqrtP);
        int24 sp = key.tickSpacing;
        int24 base = (tick / sp) * sp;
        if (tick < 0 && tick % sp != 0) base -= sp; // floor
        int24 lo = base - sp;
        int24 hi = base + 2 * sp;
        int24 minT = TickMath.minUsableTick(sp);
        int24 maxT = TickMath.maxUsableTick(sp);
        s[1] = canonicalParams(key, sqrtP);
        s[1].tickLower = lo < minT ? minT : lo;
        s[1].tickUpper = hi > maxT ? maxT : hi;
        s[1].liquidity = sizedLiquidity(sqrtP, s[1].tickLower, s[1].tickUpper, CANONICAL_LIQUIDITY);
        s[2] = canonicalParams(key, sqrtP);
        s[2].liquidity = sizedLiquidity(sqrtP, s[2].tickLower, s[2].tickUpper, SMALL_AMOUNT);
        s[3] = canonicalParams(key, sqrtP);
        s[3].liquidity = sizedLiquidity(sqrtP, s[3].tickLower, s[3].tickUpper, LARGE_AMOUNT);
    }

    /// @notice Identifies the rehearsal parameters (not the pool: records are already per pool).
    function paramsHash(RehearseParams memory p) public pure returns (bytes32) {
        return keccak256(abi.encode(p.tickLower, p.tickUpper, p.liquidity, keccak256(p.hookData)));
    }
}
