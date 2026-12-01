// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";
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
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {IMsgSender} from "@uniswap/v4-periphery/src/interfaces/IMsgSender.sol";

import {REHEARSING_SLOT} from "../simulator/ExitRehearsal.sol";
import {RehearsalEngine} from "../simulator/RehearsalEngine.sol";
import {ExitMath} from "../simulator/ExitMath.sol";
import {LeadlineShares} from "./LeadlineShares.sol";
import {HookInspector} from "../inspector/HookInspector.sol";
import {Verdict, RehearseParams} from "../types/ExitReport.sol";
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
contract LeadlineVaultHook is BaseHook, IUnlockCallback {
    using PoolIdLibrary for PoolKey;
    using CurrencyLibrary for Currency;
    using TransientStateLibrary for IPoolManager;
    using StateLibrary for IPoolManager;

    // ---------------------------------------------------------------- config
    struct Config {
        IPoolManager poolManager;
        IPositionManager positionManager;
        HookInspector inspector;
        ExitMath exitMath;
        Currency currency0;
        Currency currency1;
        address owner;
        address curator;
        uint256 maxGasPerPhase; // rehearsal gas cap per phase
        uint16 toleranceBps; // rehearsal haircut tolerance
        uint16 t2CapBps; // max haircut admitted for tier T2
        uint16 maxPositionBps; // max share of book TVL (per token) in one target pool, once seasoned
        uint16 firstTrancheBps; // cap for a target pool until it has a position that survived probation
        uint32 probationBlocks; // blocks a position must age (and pass a probe afterwards) before the cap rises
        uint32 probeMaxAge; // new money (deposit/enter) needs every position probed within this many blocks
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
        uint64 enteredBlock;
        uint64 lastProbeBlock; // last block this position's real exit was rehearsed (entry counts as the first)
        bool quarantined; // the last probe failed: no new money while true; a later passing probe clears it
        uint128 earmarked; // liquidity owed to leavers whose slice was blocked at withdrawal (see `claims`)
    }

    enum Op {
        DEPOSIT,
        WITHDRAW,
        ENTER,
        EXIT,
        CLAIM
    }

    uint256 internal constant BPS = 10_000;
    uint256 internal constant ROUNDING_WEI = 2; // add rounds up, remove rounds down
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
    /// @notice Gas cap per rehearsal phase and per isolated slice.
    uint256 public immutable maxGasPerPhase;
    ExitMath public immutable exitMath;
    /// @notice The rehearsal engine this vault delegatecalls. Deployed by the constructor; immutable.
    address public immutable engine;
    uint256 public immutable firstTrancheBps;
    uint256 public immutable probationBlocks;
    uint256 public immutable probeMaxAge;
    uint256 public immutable slippageBps;
    uint256 public immutable minBlocksBetweenEntries;

    /// @notice Can replace the curator and use the emergency exit. Fixed at deployment (put a multisig here).
    address public immutable owner;
    address public curator;
    /// @notice Liquidity of position `tokenId` owed to `owner` because its exit was blocked when they withdrew.
    mapping(uint256 tokenId => mapping(address owner => uint256)) public claims;
    /// @notice Pools the owner allows the curator to enter (the vault's own home pool needs no approval).
    mapping(PoolId => bool) public approvedPool;
    /// @notice Pools whose hook the owner accepts despite a bare DELEGATECALL (a library/immutable delegate, not a proxy).
    mapping(PoolId => bool) public delegateOk;
    uint256 public lastEntryBlock;
    Position[] internal _positions;

    bytes32 internal constant GUARD_SLOT = keccak256("leadline.vault.guard");

    // ---------------------------------------------------------------- errors / events
    error Reentrancy();
    error InvalidConfig();
    error NotCurator();
    error NotOwner();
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
    error Quarantined(uint256 index);
    error NotSelf();
    error InsufficientGas(uint256 have, uint256 need);
    error EngineDidNotRevert();
    error Haircut();
    error NothingToClaim();
    error ProbeStale(uint256 index);
    error PoolNotApproved(PoolId poolId);

    event CuratorSet(address indexed curator);
    event PoolApproved(PoolId indexed poolId, bool approved);
    event DelegateOk(PoolId indexed poolId, bool ok);
    event Deposited(address indexed payer, address indexed receiver, uint256 shares, uint256 paid0, uint256 paid1);
    event Withdrawn(address indexed owner, address indexed receiver, uint256 shares, uint256 out0, uint256 out1);
    event Entered(uint256 indexed index, uint256 tokenId, uint256 paid0, uint256 paid1);
    event Earmarked(uint256 indexed tokenId, address indexed owner, uint256 liquidity);
    event Claimed(uint256 indexed tokenId, address indexed owner, uint256 out0, uint256 out1);
    event Probed(uint256 indexed index, PoolId indexed poolId, Verdict verdict, uint256 haircutBps, bool quarantined);
    event Exited(uint256 indexed index, uint256 out0, uint256 out1);

    constructor(Config memory c)
        BaseHook(c.poolManager)
    {
        if (
            address(c.positionManager) == address(0) || address(c.inspector) == address(0) || address(c.exitMath) == address(0) || c.curator == address(0)
                || c.owner == address(0) || !(c.currency0 < c.currency1) || c.maxGasPerPhase == 0 || c.toleranceBps > BPS || c.t2CapBps > BPS
                || c.maxPositionBps == 0 || c.maxPositionBps > BPS || c.slippageBps > BPS || c.firstTrancheBps == 0
                || c.firstTrancheBps > c.maxPositionBps || c.probeMaxAge == 0
        ) revert InvalidConfig();
        positionManager = c.positionManager;
        inspector = c.inspector;
        currency0 = c.currency0;
        currency1 = c.currency1;
        toleranceBps = c.toleranceBps;
        t2CapBps = c.t2CapBps;
        maxPositionBps = c.maxPositionBps;
        firstTrancheBps = c.firstTrancheBps;
        probationBlocks = c.probationBlocks;
        probeMaxAge = c.probeMaxAge;
        slippageBps = c.slippageBps;
        minBlocksBetweenEntries = c.minBlocksBetweenEntries;
        owner = c.owner;
        curator = c.curator;
        shares = new LeadlineShares(c.name, c.symbol);
        maxGasPerPhase = c.maxGasPerPhase;
        exitMath = c.exitMath;
        engine = address(new RehearsalEngine(c.poolManager, c.positionManager, c.maxGasPerPhase, c.exitMath));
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

    // ---------------------------------------------------------------- rehearsal engine (delegatecall)
    /// @dev Runs `data` on the immutable engine in THIS contract's context (see RehearsalEngine: same sender and
    /// msgSender() as a real move). Revert data is bubbled verbatim; it is bounded because the engine copies hook
    /// return data with a cap.
    function _delegate(bytes memory data) private returns (bytes memory ret) {
        bool ok;
        (ok, ret) = engine.delegatecall(data);
        if (!ok) {
            assembly ("memory-safe") {
                revert(add(ret, 0x20), mload(ret))
            }
        }
    }

    // ---------------------------------------------------------------- roles
    function setCurator(address c) external {
        if (msg.sender != owner) revert NotOwner();
        if (c == address(0)) revert InvalidConfig();
        curator = c;
        emit CuratorSet(c);
    }

    /// @notice Owner-only pool allowlist: the curator may only choose amounts and timing inside it.
    function setPoolApproved(PoolId id, bool ok) external {
        if (msg.sender != owner) revert NotOwner();
        approvedPool[id] = ok;
        emit PoolApproved(id, ok);
    }

    /// @notice Owner-only (L9): treat this pool's hook as tier T2 instead of T3 when its ONLY upgrade signal is a bare
    /// DELEGATECALL/CALLCODE (e.g. a hook that delegates to an immutable library). Never applies to hooks with an
    /// EIP-1967 slot/beacon, a minimal-proxy or EIP-7702 shape, or unknown code. The rehearsal, probes, post-checks and
    /// the T2 haircut cap all still apply.
    function setDelegateOk(PoolId id, bool ok) external {
        if (msg.sender != owner) revert NotOwner();
        delegateOk[id] = ok;
        emit DelegateOk(id, ok);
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
        _requireFreshAndClean(); // new money only buys into positions whose real exit was just checked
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
        (uint256 max0, uint256 max1) = _gate(rp);
        uint256[2] memory idleBefore;
        (idleBefore[0], idleBefore[1]) = idleBalances();
        // [tokenId, paid0, paid1]
        uint256[3] memory res =
            abi.decode(poolManager.unlock(abi.encode(Op.ENTER, abi.encode(rp, max0, max1))), (uint256[3]));
        if (res[1] > max0 || res[2] > max1) revert Slippage();
        _positions.push(
            Position(rp.key, rp.tickLower, rp.tickUpper, res[0], res[1], res[2], rp.hookData, uint64(block.number), uint64(block.number), false, 0)
        );
        index = _positions.length - 1;
        _checkCap(rp.key.toId(), idleBefore[0], idleBefore[1]);
        lastEntryBlock = block.number;
        emit Entered(index, res[0], res[1], res[2]);
    }

    /// @dev Steps 1-3 of the gate; returns the tier and the slippage-bounded maximum cost of the real mint.
    function _gate(RehearseParams memory rp) private returns (uint256 max0, uint256 max1) {
        if (!(rp.key.currency0 == currency0 && rp.key.currency1 == currency1)) revert WrongPair();
        if (_positions.length >= MAX_POSITIONS) revert TooManyPositions();
        if (lastEntryBlock != 0 && block.number < lastEntryBlock + minBlocksBetweenEntries) {
            revert RateLimited(lastEntryBlock + minBlocksBetweenEntries);
        }
        if (address(rp.key.hooks) != address(this) && !approvedPool[rp.key.toId()]) revert PoolNotApproved(rp.key.toId());
        _requireFreshAndClean();
        // The vault's own home pool is trusted code (and our inspector can't tell its immutable delegate from a proxy:
        // it reads T3), so the tier check is skipped for it; the rehearsal as the vault below still runs.
        Tier tier = Tier.T1;
        if (address(rp.key.hooks) != address(this)) {
            Inspection memory ins = inspector.inspectAndCache(address(rp.key.hooks));
            tier = ins.tier;
            if (
                tier == Tier.T3 && delegateOk[rp.key.toId()] && !ins.noCode && !ins.codeTooLarge && !ins.eip1967Slot
                    && !ins.eip1967Beacon && !ins.eip1167Clone && !ins.eip7702Delegated
            ) tier = Tier.T2;
        }
        (uint8 v, uint256 haircutBps, uint256 added0, uint256 added1) = abi.decode(
            _delegate(abi.encodeCall(RehearsalEngine.rehearseV, (rp, toleranceBps))), (uint8, uint256, uint256, uint256)
        );
        if (Verdict(v) != Verdict.PASS) revert ExitUnsafe(Verdict(v));
        if (!_admits(tier, haircutBps)) revert TierNotAdmitted(tier);
        max0 = added0 + (added0 * slippageBps) / BPS + ROUNDING_WEI;
        max1 = added1 + (added1 * slippageBps) / BPS + ROUNDING_WEI;
    }

    // ---------------------------------------------------------------- probes (limit 1)
    /// @notice Rehearse the exit of the WHOLE current liquidity of position `index`, as the vault, on the real aged
    /// position, then revert. Permissionless: it moves no funds, and it can only mark a position bad if its real exit
    /// really is bad now. It catches what the entry rehearsal can't: age-based charges and settings changed since entry.
    /// A failing probe quarantines the position (no deposits, no entries) until a later probe passes.
    function probe(uint256 index) external nonReentrant returns (Verdict v) {
        if (index >= _positions.length) revert BadIndex();
        Position storage p = _positions[index];
        uint128 liq = positionManager.getPositionLiquidity(p.tokenId);
        if (liq == 0) {
            p.lastProbeBlock = uint64(block.number);
            p.quarantined = false; // nothing at risk
            return Verdict.PASS;
        }
        (uint8 pv, uint256 haircutBps) = abi.decode(
            _delegate(
                abi.encodeCall(
                    RehearsalEngine.probeV,
                    (RehearseParams(p.key, p.tickLower, p.tickUpper, liq, p.hookData), p.tokenId, toleranceBps)
                )
            ),
            (uint8, uint256)
        );
        v = Verdict(pv);
        bool bad = v != Verdict.PASS; // the tier was checked at entry and a deployed hook's code can't change
        p.lastProbeBlock = uint64(block.number);
        p.quarantined = bad;
        emit Probed(index, p.key.toId(), v, haircutBps, bad);
    }

    /// @dev Reverts unless every position is un-quarantined and was probed (or entered) within `probeMaxAge` blocks.
    function _requireFreshAndClean() private view {
        uint256 n = _positions.length;
        for (uint256 i; i < n; i++) {
            Position storage p = _positions[i];
            if (p.quarantined) revert Quarantined(i);
            if (block.number - p.lastProbeBlock > probeMaxAge) revert ProbeStale(i);
        }
    }

    /// @dev Same rule as HookInspector.admits: T3 never; T2 only within t2CapBps.
    function _admits(Tier tier, uint256 haircutBps) private view returns (bool) {
        return !(tier == Tier.T3 || (tier == Tier.T2 && haircutBps > t2CapBps));
    }

    /// @dev True if the target pool already holds a position (other than the newest) that aged past probation and
    /// passed a probe made after that.
    function _seasoned(PoolId target, uint256 n) private view returns (bool) {
        for (uint256 i; i + 1 < n; i++) {
            Position storage p = _positions[i];
            if (PoolId.unwrap(p.key.toId()) != PoolId.unwrap(target) || p.quarantined) continue;
            if (p.lastProbeBlock >= p.enteredBlock + probationBlocks) return true;
        }
        return false;
    }

    /// @notice Exit a position back to idle through the DECREASE path it was admitted with. Curator or owner; not
    /// rate limited (emergency exit is always allowed). Reverts if the hook now blocks the exit (stated limit).
    function exit(uint256 index) external nonReentrant returns (uint256 out0, uint256 out1) {
        if (msg.sender != curator && msg.sender != owner) revert NotCuratorOrOwner();
        if (index >= _positions.length) revert BadIndex();
        (out0, out1) = abi.decode(poolManager.unlock(abi.encode(Op.EXIT, abi.encode(index))), (uint256, uint256));
        if (_positions[index].earmarked == 0) {
            _positions[index] = _positions[_positions.length - 1];
            _positions.pop();
        }
        emit Exited(index, out0, out1);
    }

    // ---------------------------------------------------------------- unlock callback
    function unlockCallback(bytes calldata data) external onlyPoolManager returns (bytes memory) {
        bytes32 slot = REHEARSING_SLOT;
        bool rehearsing;
        assembly {
            rehearsing := tload(slot)
        }
        if (rehearsing) {
            _delegate(abi.encodeCall(RehearsalEngine.callbackV, (data))); // always reverts with the report
            revert EngineDidNotRevert();
        }
        (Op op, bytes memory payload) = abi.decode(data, (Op, bytes));
        if (op == Op.DEPOSIT) return _depositCb(payload);
        if (op == Op.WITHDRAW) return _withdrawCb(payload);
        if (op == Op.ENTER) return _enterCb(payload);
        if (op == Op.CLAIM) return _claimCb(payload);
        return _exitCb(payload);
    }

    function _depositCb(bytes memory payload) private returns (bytes memory) {
        (address payer, uint256 amt, uint256 supply, uint256 msgValue) =
            abi.decode(payload, (address, uint256, uint256, uint256));
        _collectFees();
        (uint256 idle0, uint256 idle1) = idleBalances();
        if (currency0.isAddressZero()) idle0 -= msgValue; // msg.value is not idle yet
        _eachPosition(KIND_INCREASE, amt, supply, address(0));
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

    function _withdrawCb(bytes memory payload) private returns (bytes memory) {
        (address receiver, uint256 amt, uint256 supply) = abi.decode(payload, (address, uint256, uint256));
        _collectFees();
        (uint256 idle0, uint256 idle1) = idleBalances();
        _eachPosition(KIND_DECREASE, amt, supply, receiver);
        (uint256 out0, uint256 out1) = _takePositionManagerCredit(receiver);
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
        _requireSliceGas();
        positionManager.modifyLiquiditiesWithoutUnlock{gas: maxGasPerPhase}(actions, params);
        uint256 paid0 = _settlePositionManagerDebt(currency0, address(this), address(this));
        uint256 paid1 = _settlePositionManagerDebt(currency1, address(this), address(this));
        return abi.encode(tokenId, paid0, paid1);
    }

    function _exitCb(bytes memory payload) private returns (bytes memory) {
        Position storage p = _positions[abi.decode(payload, (uint256))];
        uint128 e = p.earmarked;
        uint128 l = positionManager.getPositionLiquidity(p.tokenId) - e; // effective liquidity
        // DECREASE (the rehearsed exit) to the earmarked floor, then BURN the empty NFT only if nothing is earmarked:
        // with zero liquidity BURN never calls the pool's hook (PositionManager._burn only modifies liquidity if > 0).
        bytes memory actions = new bytes((l > 0 ? 1 : 0) + (e == 0 ? 1 : 0));
        bytes[] memory params = new bytes[](actions.length);
        uint256 k;
        if (l > 0) {
            actions[k] = bytes1(uint8(Actions.DECREASE_LIQUIDITY));
            params[k++] = abi.encode(p.tokenId, uint256(l), uint128(0), uint128(0), p.hookData);
        }
        if (e == 0) {
            actions[k] = bytes1(uint8(Actions.BURN_POSITION));
            params[k] = abi.encode(p.tokenId, uint128(0), uint128(0), p.hookData);
        }
        if (actions.length > 0) {
            _requireSliceGas();
            positionManager.modifyLiquiditiesWithoutUnlock{gas: maxGasPerPhase}(actions, params);
        }
        (uint256 out0, uint256 out1) = _takePositionManagerCredit(address(this));
        return abi.encode(out0, out1);
    }

    /// @notice Redeem the liquidity earmarked for you when your withdrawal found this position's exit blocked. Pays
    /// `receiver`. Reverts while the hook blocks the exit (your claim stays). If the hook is paying less than a fair
    /// exit (a fee), it also reverts unless you pass `acceptHaircut = true`: the fee is never taken silently, but you
    /// can choose to take it.
    function claim(uint256 tokenId, address receiver, bool acceptHaircut)
        external
        nonReentrant
        returns (uint256 out0, uint256 out1)
    {
        (out0, out1) = abi.decode(
            poolManager.unlock(abi.encode(Op.CLAIM, abi.encode(msg.sender, receiver, tokenId, acceptHaircut))),
            (uint256, uint256)
        );
        emit Claimed(tokenId, msg.sender, out0, out1);
    }

    function _claimCb(bytes memory payload) private returns (bytes memory) {
        (address who, address receiver, uint256 tokenId, bool accept) =
            abi.decode(payload, (address, address, uint256, bool));
        uint256 dl = claims[tokenId][who];
        if (dl == 0) revert NothingToClaim();
        uint256 n = _positions.length;
        for (uint256 i; i < n; i++) {
            if (_positions[i].tokenId != tokenId) continue;
            claims[tokenId][who] = 0;
            _positions[i].earmarked -= uint128(dl);
            _requireSliceGas();
            _sliceChecked(KIND_DECREASE, i, dl, !accept);
            (uint256 out0, uint256 out1) = _takePositionManagerCredit(receiver);
            return abi.encode(out0, out1);
        }
        revert NothingToClaim();
    }

    // ---------------------------------------------------------------- internals
    /// @dev Sweep accrued fees of every position to idle (DECREASE 0 credits fees), so share changes never hand
    /// accrued fees to the depositor or withdrawer.
    function _collectFees() private {
        _eachPosition(KIND_FEES, 0, 1, address(0));
        _takePositionManagerCredit(address(this));
    }

    /// @dev Extra gas handed to the isolated self-call so the PositionManager call inside it gets EXACTLY the per-phase cap,
    /// the same frame the rehearsal uses: a hook can't tell a capped rehearsal from a real move by `gasleft()`.
    uint256 private constant SLICE_OVERHEAD = 150_000;
    uint8 private constant KIND_FEES = 0; // DECREASE 0: credits accrued fees
    uint8 private constant KIND_INCREASE = 1; // deposit: INCREASE by ceil(eff_i * amt / supply)
    uint8 private constant KIND_DECREASE = 2; // withdraw: DECREASE by floor(eff_i * amt / supply)

    /// @dev Runs `kind` on every position with effective liquidity (actual - earmarked), ONE POSITION AT A TIME.
    /// Fee sweeps and withdrawals are isolated (own gas-capped self-call, no returndata copied): a position whose hook
    /// reverts, burns its gas cap, or pays out less than the reference amount just doesn't take part; a withdrawal
    /// earmarks that slice as the leaver's claim instead of failing. Deposits are not isolated: buying into a position
    /// that can't be entered would dilute holders, so the deposit reverts.
    function _eachPosition(uint8 kind, uint256 amt, uint256 supply, address leaver) private {
        uint256 n = _positions.length;
        for (uint256 i; i < n; i++) {
            Position storage p = _positions[i];
            uint256 liq = positionManager.getPositionLiquidity(p.tokenId);
            if (kind == KIND_FEES) {
                if (liq > 0) {
                    _requireSliceGas();
                    try this.slice{gas: maxGasPerPhase + SLICE_OVERHEAD}(kind, i, 0) {} catch {}
                }
                continue;
            }
            uint256 eff = liq - p.earmarked;
            uint256 dl = kind == KIND_INCREASE ? _mulDivUp(eff, amt, supply) : (eff * amt) / supply;
            if (dl == 0) continue;
            if (kind == KIND_INCREASE) {
                _requireSliceGas();
                _sliceChecked(kind, i, dl, true);
            } else {
                _requireSliceGas();
                try this.slice{gas: maxGasPerPhase + SLICE_OVERHEAD}(kind, i, dl) {}
                catch {
                    p.earmarked += uint128(dl);
                    claims[p.tokenId][leaver] += dl;
                    emit Earmarked(p.tokenId, leaver, dl);
                }
            }
        }
    }

    function _exceeds(uint256 added, uint256 haircut, uint256 toleranceBps_) private pure returns (bool) {
        uint256 tol = (added * toleranceBps_) / BPS;
        if (tol < ROUNDING_WEI) tol = ROUNDING_WEI;
        return haircut > tol;
    }

    /// @dev Before each isolated slice: the cap must really be available, so a slice is never reported blocked just
    /// because the caller supplied too little gas (a loud revert instead).
    function _requireSliceGas() private view {
        uint256 need = ((maxGasPerPhase + SLICE_OVERHEAD) * 64) / 63 + 100_000;
        if (gasleft() < need) revert InsufficientGas(gasleft(), need);
    }

    /// @dev Only the vault itself (isolated self-call from `_eachPosition`).
    function slice(uint8 kind, uint256 i, uint256 dl) external {
        if (msg.sender != address(this)) revert NotSelf();
        _sliceChecked(kind, i, dl, true);
    }

    /// @dev One action on one position, checked against the same-instant reference (what a hook-free action of exactly
    /// this size pays/costs at the current price, from ExitMath). A DECREASE must pay at least the reference; an INCREASE
    /// must cost at most the reference; both within the tolerance, else `Haircut`. So the real, partial-sized operation
    /// is measured, not just the canonical-sized rehearsal: a hook that charges only some sizes, callers or moments
    /// is treated like one that blocks. The reference is only compared, never used to price shares.
    function _sliceChecked(uint8 kind, uint256 i, uint256 dl, bool enforce) private {
        Position storage p = _positions[i];
        bool inc = kind == KIND_INCREASE;
        bool check = kind != KIND_FEES && enforce;
        int256 b0;
        int256 b1;
        if (check) {
            b0 = poolManager.currencyDelta(address(positionManager), currency0);
            b1 = poolManager.currencyDelta(address(positionManager), currency1);
        }
        bytes memory actions = abi.encodePacked(uint8(inc ? Actions.INCREASE_LIQUIDITY : Actions.DECREASE_LIQUIDITY));
        bytes[] memory params = new bytes[](1);
        uint128 bound = inc ? type(uint128).max : 0;
        params[0] = abi.encode(p.tokenId, dl, bound, bound, p.hookData);
        positionManager.modifyLiquiditiesWithoutUnlock{gas: maxGasPerPhase}(actions, params);
        if (check) {
            (uint160 sqrtP, int24 tick,,) = poolManager.getSlot0(p.key.toId());
            (uint256 r0, uint256 r1) = exitMath.referenceAmounts(sqrtP, tick, p.tickLower, p.tickUpper, uint128(dl));
            int256 m0 = poolManager.currencyDelta(address(positionManager), currency0) - b0; // + received / - paid
            int256 m1 = poolManager.currencyDelta(address(positionManager), currency1) - b1;
            if (_off(r0, m0, inc) || _off(r1, m1, inc)) revert Haircut();
        }
    }

    /// @dev True when the real movement `m` (+ received, - paid) is worse than reference `r` beyond the tolerance.
    function _off(uint256 r, int256 m, bool inc) private view returns (bool) {
        if (inc) {
            uint256 paid = m < 0 ? uint256(-m) : 0;
            return _exceeds(r, paid > r ? paid - r : 0, toleranceBps);
        }
        uint256 got = m > 0 ? uint256(m) : 0;
        return _exceeds(r, r > got ? r - got : 0, toleranceBps);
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
        uint256 cap = _seasoned(target, n) ? maxPositionBps : firstTrancheBps;
        if (t0 * BPS > cap * all0) revert CapExceeded(0);
        if (t1 * BPS > cap * all1) revert CapExceeded(1);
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
        returns (
            PoolId poolId,
            uint256 tokenId,
            uint128 liquidity,
            uint256 book0,
            uint256 book1,
            uint64 lastProbeBlock,
            bool quarantined,
            uint128 earmarked
        )
    {
        Position storage p = _positions[i];
        return (
            p.key.toId(),
            p.tokenId,
            positionManager.getPositionLiquidity(p.tokenId),
            p.book0,
            p.book1,
            p.lastProbeBlock,
            p.quarantined,
            p.earmarked
        );
    }
}
