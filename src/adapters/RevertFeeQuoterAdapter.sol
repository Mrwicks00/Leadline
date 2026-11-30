// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {PositionInfo} from "@uniswap/v4-periphery/src/libraries/PositionInfoLibrary.sol";

import {IPositionFeeQuoter} from "../interfaces/IPositionFeeQuoter.sol";
import {VerdictRegistry} from "../registry/VerdictRegistry.sol";
import {RegistryVerdict, StoredVerdict} from "../types/Record.sol";

/// @title RevertFeeQuoterAdapter
/// @notice Feeds a lending protocol's `IPositionFeeQuoter` call from the VerdictRegistry. FEES ONLY: it can say how
/// much of a position's fees the hook takes; it cannot express a lock or a principal haircut, so for anything but a
/// fresh PASS it REVERTS (fail closed) instead of returning a number that looks safe.
///
/// - PASS (fresh): owed = ceil(grossFees * haircutBps / 10_000) per token, where `haircutBps` is the worst measured
///   exit haircut in the stored rehearsal. Assumption (stated limit): the hook's cut applies proportionally to fees.
///   A PASS has a haircut within the registry's tolerance, so this is usually 0 and at most a few bps.
/// - BLOCK_* / UNVERIFIED (never recorded or stale): revert with a clear error.
/// - Unknown / burnt position: revert.
///
/// Registering: a lender that wants "an explicit trusted fee quoter per hook" registers this one contract for each
/// hook address; it resolves the pool from the tokenId itself.
/// Consequence of failing closed (stated in docs/THREAT_MODEL.md): if a hook later turns BLOCK or the verdict goes
/// stale, the lender's valuation of positions already admitted reverts until someone re-records the pool.
contract RevertFeeQuoterAdapter is IPositionFeeQuoter {
    using PoolIdLibrary for PoolKey;

    uint256 internal constant BPS = 10_000;

    IPositionManager public immutable positionManager;
    VerdictRegistry public immutable registry;
    /// @notice How old (in blocks) a verdict may be for THIS adapter: the lender's own freshness choice, independent
    /// of the registry's default window.
    uint64 public immutable maxAge;

    error ZeroAddress();
    error InvalidConfig();
    error UnknownPosition(uint256 tokenId);
    /// @dev No verdict, or one older than this adapter's `maxAge`. Call `registry.recordCanonical(key)`.
    error Unverified(PoolId poolId);
    /// @dev The registry says this pool's exit is not safe; a fee number would mislead.
    error Blocked(PoolId poolId, RegistryVerdict verdict);

    constructor(IPositionManager _positionManager, VerdictRegistry _registry, uint64 _maxAge) {
        if (address(_positionManager) == address(0) || address(_registry) == address(0)) revert ZeroAddress();
        if (_maxAge == 0 || _maxAge > _registry.MAX_WINDOW()) revert InvalidConfig();
        maxAge = _maxAge;
        positionManager = _positionManager;
        registry = _registry;
    }

    /// @inheritdoc IPositionFeeQuoter
    function quoteProtocolFees(uint256 tokenId, uint128 grossFees0, uint128 grossFees1)
        external
        view
        returns (uint256 owed0, uint256 owed1)
    {
        PoolId id = poolIdOf(tokenId);
        (RegistryVerdict v, StoredVerdict memory rec) = registry.latest(id, maxAge);
        if (v == RegistryVerdict.UNVERIFIED) revert Unverified(id);
        if (v != RegistryVerdict.PASS) revert Blocked(id, v);
        owed0 = owedFor(grossFees0, rec.haircutBps);
        owed1 = owedFor(grossFees1, rec.haircutBps);
    }

    /// @notice The same quote WITHOUT ever reverting, for a lender that must keep valuing and liquidating other
    /// positions when one pool is unverified or blocked (L8). `status`: 0 = OK (owed numbers are valid), 1 = unknown or
    /// burnt position, 2 = unverified/stale, 3 = blocked (see `verdict`). On anything but OK the owed numbers are 0 and
    /// MUST NOT be read as "no fees": the lender decides what an unquotable position means (e.g. value it at zero).
    function tryQuote(uint256 tokenId, uint128 grossFees0, uint128 grossFees1)
        external
        view
        returns (uint8 status, RegistryVerdict verdict, uint256 owed0, uint256 owed1)
    {
        PoolKey memory key;
        try positionManager.getPoolAndPositionInfo(tokenId) returns (PoolKey memory k, PositionInfo) {
            key = k;
        } catch {
            return (1, RegistryVerdict.UNVERIFIED, 0, 0);
        }
        if (key.tickSpacing == 0) return (1, RegistryVerdict.UNVERIFIED, 0, 0);
        StoredVerdict memory rec;
        try registry.latest(key.toId(), maxAge) returns (RegistryVerdict v, StoredVerdict memory r) {
            verdict = v;
            rec = r;
        } catch {
            return (2, RegistryVerdict.UNVERIFIED, 0, 0);
        }
        if (verdict == RegistryVerdict.UNVERIFIED) return (2, verdict, 0, 0);
        if (verdict != RegistryVerdict.PASS) return (3, verdict, 0, 0);
        return (0, verdict, owedFor(grossFees0, rec.haircutBps), owedFor(grossFees1, rec.haircutBps));
    }

    /// @notice The pool a position belongs to.
    function poolIdOf(uint256 tokenId) public view returns (PoolId) {
        (PoolKey memory key,) = positionManager.getPoolAndPositionInfo(tokenId);
        if (key.tickSpacing == 0) revert UnknownPosition(tokenId); // unset key: never minted or burnt
        return key.toId();
    }

    /// @notice ceil(gross * bps / 10_000): rounds toward more fees owed (conservative for valuation).
    function owedFor(uint256 gross, uint256 bps) public pure returns (uint256) {
        if (gross == 0 || bps == 0) return 0;
        return (gross * bps + BPS - 1) / BPS;
    }
}
