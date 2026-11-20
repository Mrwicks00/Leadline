// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {SafeTransferLib} from "solmate/src/utils/SafeTransferLib.sol";
import {ERC20 as SolERC20} from "solmate/src/tokens/ERC20.sol";

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TransientStateLibrary} from "@uniswap/v4-core/src/libraries/TransientStateLibrary.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {IMsgSender} from "@uniswap/v4-periphery/src/interfaces/IMsgSender.sol";

import {ExitRehearsal} from "../simulator/ExitRehearsal.sol";
import {LeadlineShares} from "./LeadlineShares.sol";
import {HookInspector} from "../inspector/HookInspector.sol";
import {ExitReport, Verdict, Path, ExitPath, RehearseParams} from "../types/ExitReport.sol";
import {Inspection, Tier} from "../types/Inspection.sol";

/// @title LeadlineVaultHook
/// @notice A curated liquidity vault for one currency pair whose curator cannot move depositor money into a pool it
/// can't safely exit.
///
/// - Depositors hold shares (`shares`, a LeadlineShares ERC20 only this vault can mint/burn). Every position is a PositionManager NFT owned by this contract.
/// - The vault is also the hook of its own "home" pool(s) for the pair: only the vault may add/remove liquidity
///   there (beforeAdd/RemoveLiquidity), so outside LPs can't dilute or game it.
/// - The curator moves idle funds into positions with `enter`. Every entry is gated IN THE SAME TRANSACTION by a
///   rehearsal run AS THE VAULT (same sender = PositionManager, same msgSender() = this vault, same tokenId, same
///   hookData, same amounts, the DECREASE exit the vault will later use) plus the inspector's tier. Nothing moves
///   unless both pass. A stored registry verdict is never trusted for this.
/// - Shares are claims on liquidity units, never priced with spot (V-07): a deposit of `s` shares adds
///   ceil(L_i * s / S) liquidity to every position plus a ceil pro-rata share of idle balances, and pays what the
///   PoolManager charges; a withdrawal removes floor(L_i * s / S) and pays out what the PoolManager returns. Fees
///   are swept to idle before any share change, so newcomers can't capture them.
/// - The curator can only mint into vault-owned positions and exit them back to idle; there is no transfer of funds
///   to any address other than a withdrawing depositor's chosen receiver.
contract LeadlineVaultHook is BaseHook, ExitRehearsal, Ownable, IUnlockCallback {
    using PoolIdLibrary for PoolKey;
    using CurrencyLibrary for Currency;
    using TransientStateLibrary for IPoolManager;

    // ---------------------------------------------------------------- config
    struct Config {
        IPoolManager poolManager;
        IPositionManager positionManager;
        HookInspector inspector;
        Currency currency0;
        Currency currency1;
        address owner;
        address curator;
        uint256 maxGasPerPhase; // rehearsal gas cap per phase
        uint16 toleranceBps; // rehearsal haircut tolerance
        uint16 t2CapBps; // max haircut admitted for tier T2
        uint16 maxPositionBps; // max share of book TVL (per token) in one target pool
        uint16 slippageBps; // real move may cost at most rehearsal + this
        uint32 minBlocksBetweenEntries; // curator rate limit
        string name;
        string symbol;
    }

    struct Position {
        PoolKey key;
        int24 tickLower;
        int24 tickUpper;
        uint256 tokenId;
        uint256 book0; // amounts paid at entry (book value, used only for exposure caps, never for share pricing)
        uint256 book1;
        bytes hookData; // the hookData that was rehearsed; reused for every later add/remove on this position
    }

    enum Op {
        DEPOSIT,
        WITHDRAW,
        ENTER,
        EXIT
    }

    uint256 public constant MAX_POSITIONS = 4;
    uint256 public constant INITIAL_SHARES = 1e18;

    IPositionManager public immutable positionManager;
    LeadlineShares public immutable shares;
    HookInspector public immutable inspector;
    Currency public immutable currency0;
    Currency public immutable currency1;
    uint256 public immutable toleranceBps;
    uint256 public immutable t2CapBps;
    uint256 public immutable maxPositionBps;
    uint256 public immutable slippageBps;
    uint256 public immutable minBlocksBetweenEntries;

    address public curator;
    uint256 public lastEntryBlock;
    Position[] internal _positions;

    bytes32 internal constant GUARD_SLOT = keccak256("leadline.vault.guard");

    // ---------------------------------------------------------------- errors / events
    error Reentrancy();
    error InvalidConfig();
    error NotCurator();
    error NotCuratorOrOwner();
    error WrongPair();
    error OnlyVaultLiquidity();
    error TooManyPositions();
    error RateLimited(uint256 nextBlock);
    error ExitUnsafe(Verdict verdict);
    error TierNotAdmitted(Tier tier);
    error CapExceeded(uint256 tokenIndex);
    error Slippage();
    error ZeroShares();
    error BadIndex();
    error BadValue();

    event CuratorSet(address indexed curator);
    event Deposited(address indexed payer, address indexed receiver, uint256 shares, uint256 paid0, uint256 paid1);
    event Withdrawn(address indexed owner, address indexed receiver, uint256 shares, uint256 out0, uint256 out1);
    event Entered(
        uint256 indexed index, PoolId indexed poolId, uint256 tokenId, uint128 liquidity, uint256 paid0, uint256 paid1, Tier tier
    );
    /// @dev Compact: the full ExitReport is what `VerdictRegistry` publishes; here only what the gate used.
    event EntryRehearsed(
        PoolId indexed poolId, Verdict verdict, uint256 haircutBps, uint256 added0, uint256 added1, uint256 returned0, uint256 returned1
    );
    event Exited(uint256 indexed index, PoolId indexed poolId, uint256 out0, uint256 out1);

    constructor(Config memory c)
        BaseHook(c.poolManager)
        ExitRehearsal(c.maxGasPerPhase)
        Ownable(c.owner)
    {
        if (
            address(c.positionManager) == address(0) || address(c.inspector) == address(0) || c.curator == address(0)
                || !(c.currency0 < c.currency1) || c.maxGasPerPhase == 0 || c.toleranceBps > BPS || c.t2CapBps > BPS
                || c.maxPositionBps == 0 || c.maxPositionBps > BPS || c.slippageBps > BPS
        ) revert InvalidConfig();
        positionManager = c.positionManager;
        inspector = c.inspector;
        currency0 = c.currency0;
        currency1 = c.currency1;
        toleranceBps = c.toleranceBps;
        t2CapBps = c.t2CapBps;
        maxPositionBps = c.maxPositionBps;
        slippageBps = c.slippageBps;
        minBlocksBetweenEntries = c.minBlocksBetweenEntries;
        curator = c.curator;
        shares = new LeadlineShares(c.name, c.symbol);
        emit CuratorSet(c.curator);
    }

    receive() external payable {}

    // ---------------------------------------------------------------- modifiers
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

    // ---------------------------------------------------------------- hook (the vault's own pools)
    function getHookPermissions() public pure override returns (Hooks.Permissions memory p) {
        p.beforeInitialize = true;
        p.beforeAddLiquidity = true;
        p.beforeRemoveLiquidity = true;
    }

    /// @dev Home pools must be for the vault's pair.
    function _beforeInitialize(address, PoolKey calldata key, uint160) internal view override returns (bytes4) {
        if (!(key.currency0 == currency0 && key.currency1 == currency1)) revert WrongPair();
        return this.beforeInitialize.selector;
    }

    function _beforeAddLiquidity(address sender, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        internal
        view
        override
        returns (bytes4)
    {
        _onlyVaultLiquidity(sender);
        return this.beforeAddLiquidity.selector;
    }

    function _beforeRemoveLiquidity(address sender, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        internal
        view
        override
        returns (bytes4)
    {
        _onlyVaultLiquidity(sender);
        return this.beforeRemoveLiquidity.selector;
    }

    /// @dev Only liquidity changes the vault itself makes through the (trusted, immutable) PositionManager.
    function _onlyVaultLiquidity(address sender) private view {
        if (sender != address(positionManager) || IMsgSender(address(positionManager)).msgSender() != address(this)) {
            revert OnlyVaultLiquidity();
        }
    }

    // ---------------------------------------------------------------- ExitRehearsal plumbing
    function _pm() internal view override returns (IPoolManager) {
        return poolManager;
    }

    function _posm() internal view override returns (IPositionManager) {
        return positionManager;
    }

    /// @dev The vault only rehearses on the PositionManager path (as itself); the direct path is never used.
    function _directModify(RehearseParams memory, int256)
        internal
        pure
        override
        returns (bool, bytes memory, bool, uint256)
    {
        revert BurnNeedsPositionManager();
    }

    // ---------------------------------------------------------------- roles
    function setCurator(address c) external onlyOwner {
        if (c == address(0)) revert InvalidConfig();
        curator = c;
        emit CuratorSet(c);
    }

    // ---------------------------------------------------------------- depositors
    /// @notice Buy `shares` pro-rata: adds ceil(L_i*shares/S) to every position + ceil pro-rata idle. Pays what the
    /// PoolManager charges, bounded by `max0`/`max1`. Native ETH: send at least the ETH needed; the rest is refunded.
    /// First deposit (no shares outstanding): `shares` is ignored; exactly `max0`/`max1` go idle and INITIAL_SHARES
    /// are minted (native ETH: msg.value must equal max0).
    function deposit(uint256 amount, uint256 max0, uint256 max1, address receiver)
        external
        payable
        nonReentrant
        returns (uint256 paid0, uint256 paid1)
    {
        if (!currency0.isAddressZero() && msg.value != 0) revert BadValue();
        uint256 supply = shares.totalSupply();
        if (supply == 0) {
            if (max0 == 0 && max1 == 0) revert ZeroShares();
            if (currency0.isAddressZero() && msg.value != max0) revert BadValue();
            _pullIdle(currency0, msg.sender, max0);
            _pullIdle(currency1, msg.sender, max1);
            shares.mint(receiver, INITIAL_SHARES);
            emit Deposited(msg.sender, receiver, INITIAL_SHARES, max0, max1);
            return (max0, max1);
        }
        if (amount == 0) revert ZeroShares();
        bytes memory ret = poolManager.unlock(
            abi.encode(Op.DEPOSIT, abi.encode(msg.sender, amount, supply, msg.value))
        );
        (paid0, paid1) = abi.decode(ret, (uint256, uint256));
        if (paid0 == 0 && paid1 == 0) revert ZeroShares(); // never mint shares for nothing
        if (paid0 > max0 || paid1 > max1) revert Slippage();
        shares.mint(receiver, amount);
        if (currency0.isAddressZero() && msg.value > paid0) currency0.transfer(msg.sender, msg.value - paid0);
        emit Deposited(msg.sender, receiver, amount, paid0, paid1);
    }

    /// @notice Burn `shares` for floor(L_i*shares/S) of every position (via the rehearsed DECREASE exit) + floor
    /// pro-rata idle, sent to `receiver`.
    function withdraw(uint256 amount, uint256 min0, uint256 min1, address receiver)
        external
        nonReentrant
        returns (uint256 out0, uint256 out1)
    {
        if (amount == 0) revert ZeroShares();
        uint256 supply = shares.totalSupply();
        shares.burn(msg.sender, amount);
        bytes memory ret = poolManager.unlock(abi.encode(Op.WITHDRAW, abi.encode(receiver, amount, supply)));
        uint256 idle0;
        uint256 idle1;
        (out0, out1, idle0, idle1) = abi.decode(ret, (uint256, uint256, uint256, uint256));
        if (idle0 > 0) currency0.transfer(receiver, idle0);
        if (idle1 > 0) currency1.transfer(receiver, idle1);
        out0 += idle0;
        out1 += idle1;
        if (out0 < min0 || out1 < min1) revert Slippage();
        emit Withdrawn(msg.sender, receiver, amount, out0, out1);
    }

    // ---------------------------------------------------------------- curator
    /// @notice Move idle funds into a new position. Gate (all in this transaction):
    ///   1. pair matches, position count, rate limit;
    ///   2. inspector tier (bytecode scan cached by codehash) admits the hook;
    ///   3. rehearsal AS THE VAULT of exactly this mint + its DECREASE exit is PASS at `toleranceBps`;
    ///   4. the real mint costs at most the rehearsal + `slippageBps`;
    ///   5. the target's book exposure stays within `maxPositionBps` of book TVL.
    function enter(PoolKey calldata key, int24 tickLower, int24 tickUpper, uint128 liquidity, bytes calldata hookData)
        external
        nonReentrant
        returns (uint256 index)
    {
        if (msg.sender != curator) revert NotCurator();
        return _enter(RehearseParams(key, tickLower, tickUpper, liquidity, hookData));
    }

    function _enter(RehearseParams memory rp) private returns (uint256 index) {
        (Tier tier, uint256 max0, uint256 max1) = _gate(rp);
        uint256[2] memory idleBefore;
        (idleBefore[0], idleBefore[1]) = idleBalances();
        // [tokenId, paid0, paid1]
        uint256[3] memory res =
            abi.decode(poolManager.unlock(abi.encode(Op.ENTER, abi.encode(rp, max0, max1))), (uint256[3]));
        if (res[1] > max0 || res[2] > max1) revert Slippage();
        _positions.push(Position(rp.key, rp.tickLower, rp.tickUpper, res[0], res[1], res[2], rp.hookData));
        index = _positions.length - 1;
        _checkCap(rp.key.toId(), idleBefore[0], idleBefore[1]);
        lastEntryBlock = block.number;
        emit Entered(index, rp.key.toId(), res[0], rp.liquidity, res[1], res[2], tier);
    }

    /// @dev Steps 1-3 of the gate; returns the tier and the slippage-bounded maximum cost of the real mint.
    function _gate(RehearseParams memory rp) private returns (Tier tier, uint256 max0, uint256 max1) {
        if (!(rp.key.currency0 == currency0 && rp.key.currency1 == currency1)) revert WrongPair();
        if (_positions.length >= MAX_POSITIONS) revert TooManyPositions();
        if (lastEntryBlock != 0 && block.number < lastEntryBlock + minBlocksBetweenEntries) {
            revert RateLimited(lastEntryBlock + minBlocksBetweenEntries);
        }
        Inspection memory ins = inspector.inspectAndCache(address(rp.key.hooks));
        ExitReport memory r = _rehearse(rp, Path.POSITION_MANAGER, ExitPath.DECREASE);
        Verdict v = _classify(r, toleranceBps);
        emit EntryRehearsed(rp.key.toId(), v, r.haircutBps, r.added0, r.added1, r.returned0, r.returned1);
        if (v != Verdict.PASS) revert ExitUnsafe(v);
        // HookInspector.admits rule: T3 never; T2 only within t2CapBps
        if (ins.tier == Tier.T3 || (ins.tier == Tier.T2 && r.haircutBps > t2CapBps)) revert TierNotAdmitted(ins.tier);
        tier = ins.tier;
        max0 = r.added0 + (r.added0 * slippageBps) / BPS + ROUNDING_WEI;
        max1 = r.added1 + (r.added1 * slippageBps) / BPS + ROUNDING_WEI;
    }

    /// @notice Exit a position back to idle through the DECREASE path it was admitted with. Curator or owner; not
    /// rate limited (emergency exit is always allowed). Reverts if the hook now blocks the exit (stated limit).
    function exit(uint256 index) external nonReentrant returns (uint256 out0, uint256 out1) {
        if (msg.sender != curator && msg.sender != owner()) revert NotCuratorOrOwner();
        if (index >= _positions.length) revert BadIndex();
        PoolId id = _positions[index].key.toId();
        (out0, out1) = abi.decode(poolManager.unlock(abi.encode(Op.EXIT, abi.encode(index))), (uint256, uint256));
        _positions[index] = _positions[_positions.length - 1];
        _positions.pop();
        emit Exited(index, id, out0, out1);
    }

    // ---------------------------------------------------------------- unlock callback
    function unlockCallback(bytes calldata data) external onlyPoolManager returns (bytes memory) {
        if (_isRehearsing()) _rehearsalCallback(data); // always reverts with the report
        (Op op, bytes memory payload) = abi.decode(data, (Op, bytes));
        if (op == Op.DEPOSIT) return _depositCb(payload);
        if (op == Op.WITHDRAW) return _withdrawCb(payload);
        if (op == Op.ENTER) return _enterCb(payload);
        return _exitCb(payload);
    }

    function _depositCb(bytes memory payload) private returns (bytes memory) {
        (address payer, uint256 amt, uint256 supply, uint256 msgValue) =
            abi.decode(payload, (address, uint256, uint256, uint256));
        _collectFees();
        (uint256 idle0, uint256 idle1) = idleBalances();
        if (currency0.isAddressZero()) idle0 -= msgValue; // msg.value is not idle yet
        _increaseAll(amt, supply);
        uint256 debt0 = _settlePositionManagerDebt(currency0, payer, payer);
        uint256 debt1 = _settlePositionManagerDebt(currency1, payer, payer);
        uint256 idleIn0 = _mulDivUp(idle0, amt, supply);
        uint256 idleIn1 = _mulDivUp(idle1, amt, supply);
        if (currency0.isAddressZero()) {
            if (msgValue < debt0 + idleIn0) revert BadValue();
        } else {
            _pullIdle(currency0, payer, idleIn0);
        }
        _pullIdle(currency1, payer, idleIn1);
        return abi.encode(debt0 + idleIn0, debt1 + idleIn1);
    }

    /// @dev INCREASE every non-empty position by ceil(L_i * amt / supply), batched in one PositionManager call.
    function _increaseAll(uint256 amt, uint256 supply) private {
        uint256 n = _positions.length;
        if (n == 0) return;
        bytes memory actions = new bytes(n);
        bytes[] memory params = new bytes[](n);
        uint256 k;
        for (uint256 i; i < n; i++) {
            Position storage p = _positions[i];
            uint256 dl = _mulDivUp(positionManager.getPositionLiquidity(p.tokenId), amt, supply);
            if (dl == 0) continue; // emptied position: nothing to buy into (PoolManager rejects 0 on empty)
            actions[k] = bytes1(uint8(Actions.INCREASE_LIQUIDITY));
            params[k] = abi.encode(p.tokenId, dl, type(uint128).max, type(uint128).max, p.hookData);
            k++;
        }
        if (k == 0) return;
        assembly {
            mstore(actions, k)
            mstore(params, k)
        }
        positionManager.modifyLiquiditiesWithoutUnlock(actions, params);
    }

    function _withdrawCb(bytes memory payload) private returns (bytes memory) {
        (address receiver, uint256 amt, uint256 supply) = abi.decode(payload, (address, uint256, uint256));
        _collectFees();
        (uint256 idle0, uint256 idle1) = idleBalances();
        uint256 n = _positions.length;
        uint256 out0;
        uint256 out1;
        if (n > 0) {
            bytes memory actions = new bytes(n);
            bytes[] memory params = new bytes[](n);
            uint256 k;
            for (uint256 i; i < n; i++) {
                Position storage p = _positions[i];
                uint256 dl = (uint256(positionManager.getPositionLiquidity(p.tokenId)) * amt) / supply;
                if (dl == 0) continue;
                actions[k] = bytes1(uint8(Actions.DECREASE_LIQUIDITY));
                params[k] = abi.encode(p.tokenId, dl, uint128(0), uint128(0), p.hookData);
                k++;
            }
            if (k > 0) {
                assembly {
                    mstore(actions, k)
                    mstore(params, k)
                }
                positionManager.modifyLiquiditiesWithoutUnlock(actions, params);
            }
            (out0, out1) = _takePositionManagerCredit(receiver);
        }
        return abi.encode(out0, out1, (idle0 * amt) / supply, (idle1 * amt) / supply);
    }

    function _enterCb(bytes memory payload) private returns (bytes memory) {
        (RehearseParams memory rp, uint256 max0, uint256 max1) = abi.decode(payload, (RehearseParams, uint256, uint256));
        uint256 tokenId = positionManager.nextTokenId();
        bytes memory actions = abi.encodePacked(uint8(Actions.MINT_POSITION));
        bytes[] memory params = new bytes[](1);
        params[0] = abi.encode(
            rp.key, rp.tickLower, rp.tickUpper, uint256(rp.liquidity), _u128(max0), _u128(max1), address(this), rp.hookData
        );
        positionManager.modifyLiquiditiesWithoutUnlock(actions, params);
        uint256 paid0 = _settlePositionManagerDebt(currency0, address(this), address(this));
        uint256 paid1 = _settlePositionManagerDebt(currency1, address(this), address(this));
        return abi.encode(tokenId, paid0, paid1);
    }

    function _exitCb(bytes memory payload) private returns (bytes memory) {
        uint256 index = abi.decode(payload, (uint256));
        Position storage p = _positions[index];
        uint128 l = positionManager.getPositionLiquidity(p.tokenId);
        bytes memory actions;
        bytes[] memory params;
        if (l > 0) {
            // DECREASE (the rehearsed exit) to zero, then BURN the empty NFT: with zero liquidity BURN never calls
            // the pool's hook (PositionManager._burn only modifies liquidity if > 0).
            actions = abi.encodePacked(uint8(Actions.DECREASE_LIQUIDITY), uint8(Actions.BURN_POSITION));
            params = new bytes[](2);
            params[0] = abi.encode(p.tokenId, uint256(l), uint128(0), uint128(0), p.hookData);
            params[1] = abi.encode(p.tokenId, uint128(0), uint128(0), p.hookData);
        } else {
            actions = abi.encodePacked(uint8(Actions.BURN_POSITION));
            params = new bytes[](1);
            params[0] = abi.encode(p.tokenId, uint128(0), uint128(0), p.hookData);
        }
        positionManager.modifyLiquiditiesWithoutUnlock(actions, params);
        (uint256 out0, uint256 out1) = _takePositionManagerCredit(address(this));
        return abi.encode(out0, out1);
    }

    // ---------------------------------------------------------------- internals
    /// @dev Sweep accrued fees of every position to idle (DECREASE 0 credits fees), so share changes never hand
    /// accrued fees to the depositor or withdrawer.
    function _collectFees() private {
        uint256 n = _positions.length;
        if (n == 0) return;
        bytes memory actions = new bytes(n);
        bytes[] memory params = new bytes[](n);
        uint256 k;
        for (uint256 i; i < n; i++) {
            Position storage p = _positions[i];
            if (positionManager.getPositionLiquidity(p.tokenId) == 0) continue; // PoolManager rejects 0-on-empty
            actions[k] = bytes1(uint8(Actions.DECREASE_LIQUIDITY));
            params[k] = abi.encode(p.tokenId, uint256(0), uint128(0), uint128(0), p.hookData);
            k++;
        }
        if (k == 0) return;
        assembly {
            mstore(actions, k)
            mstore(params, k)
        }
        positionManager.modifyLiquiditiesWithoutUnlock(actions, params);
        _takePositionManagerCredit(address(this));
    }

    /// @dev Pays whatever the PositionManager owes the PoolManager in `c` via settleFor, from `payer` (an
    /// approving depositor) or from the vault's own idle balance. If instead the PositionManager is OWED in `c` (a hook
    /// rebate on add), that credit goes to `creditTo`. Returns the amount paid.
    function _settlePositionManagerDebt(Currency c, address payer, address creditTo) private returns (uint256 debt) {
        int256 d = poolManager.currencyDelta(address(positionManager), c);
        if (d > 0) {
            bytes memory actions = abi.encodePacked(uint8(Actions.TAKE));
            bytes[] memory params = new bytes[](1);
            params[0] = abi.encode(c, creditTo, uint256(d));
            positionManager.modifyLiquiditiesWithoutUnlock(actions, params);
            return 0;
        }
        if (d == 0) return 0;
        debt = uint256(-d);
        if (c.isAddressZero()) {
            poolManager.settleFor{value: debt}(address(positionManager));
        } else {
            poolManager.sync(c);
            if (payer == address(this)) {
                c.transfer(address(poolManager), debt);
            } else {
                SafeTransferLib.safeTransferFrom(SolERC20(Currency.unwrap(c)), payer, address(poolManager), debt);
            }
            poolManager.settleFor(address(positionManager));
        }
    }

    /// @dev Credit sitting on the PositionManager's account goes to `to` via the PositionManager's TAKE_PAIR.
    function _takePositionManagerCredit(address to) private returns (uint256 c0, uint256 c1) {
        int256 d0 = poolManager.currencyDelta(address(positionManager), currency0);
        int256 d1 = poolManager.currencyDelta(address(positionManager), currency1);
        c0 = d0 > 0 ? uint256(d0) : 0;
        c1 = d1 > 0 ? uint256(d1) : 0;
        if (c0 == 0 && c1 == 0) return (0, 0);
        bytes memory actions = abi.encodePacked(uint8(Actions.TAKE_PAIR));
        bytes[] memory params = new bytes[](1);
        params[0] = abi.encode(currency0, currency1, to);
        positionManager.modifyLiquiditiesWithoutUnlock(actions, params);
    }

    function _pullIdle(Currency c, address from, uint256 amount) private {
        if (amount == 0 || c.isAddressZero()) return; // native arrives as msg.value
        SafeTransferLib.safeTransferFrom(SolERC20(Currency.unwrap(c)), from, address(this), amount);
    }

    /// @dev Per-token book exposure to the target pool must stay within maxPositionBps of book TVL (idle before the
    /// move + all position books). Book values are entry costs: no spot price is used.
    function _checkCap(PoolId target, uint256 idle0Before, uint256 idle1Before) private view {
        uint256 t0;
        uint256 t1;
        uint256 all0 = idle0Before;
        uint256 all1 = idle1Before;
        uint256 n = _positions.length;
        for (uint256 i; i < n; i++) {
            Position storage p = _positions[i];
            all0 += p.book0;
            all1 += p.book1;
            if (PoolId.unwrap(p.key.toId()) == PoolId.unwrap(target)) {
                t0 += p.book0;
                t1 += p.book1;
            }
        }
        // the new position's cost left idle and entered its book: count it once
        Position storage last = _positions[n - 1];
        all0 -= last.book0;
        all1 -= last.book1;
        if (t0 * BPS > maxPositionBps * all0) revert CapExceeded(0);
        if (t1 * BPS > maxPositionBps * all1) revert CapExceeded(1);
    }

    function _mulDivUp(uint256 a, uint256 b, uint256 d) private pure returns (uint256) {
        return a == 0 ? 0 : (a * b + d - 1) / d;
    }

    function _u128(uint256 x) private pure returns (uint128) {
        return x > type(uint128).max ? type(uint128).max : uint128(x);
    }

    // ---------------------------------------------------------------- views
    function idleBalances() public view returns (uint256 idle0, uint256 idle1) {
        idle0 = currency0.balanceOfSelf();
        idle1 = currency1.balanceOfSelf();
    }

    function positionCount() external view returns (uint256) {
        return _positions.length;
    }

    function positionAt(uint256 i)
        external
        view
        returns (PoolId poolId, uint256 tokenId, uint128 liquidity, uint256 book0, uint256 book1)
    {
        Position storage p = _positions[i];
        return (p.key.toId(), p.tokenId, positionManager.getPositionLiquidity(p.tokenId), p.book0, p.book1);
    }

    function positionKey(uint256 i) external view returns (PoolKey memory) {
        return _positions[i].key;
    }
}
