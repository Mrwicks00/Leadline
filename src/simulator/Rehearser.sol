// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";

import {ExitRehearsal} from "./ExitRehearsal.sol";
import {ExitMath} from "./ExitMath.sol";
import {ExitReport, Path, ExitPath, RehearseParams} from "../types/ExitReport.sol";

/// @title Rehearser
/// @notice Implementation behind the public simulator's one-off rehearsers (EIP-1167 clones). Every public rehearsal
/// runs from a FRESH clone, so the actor hooks see (`msgSender()`, position owner) is an address nobody could have
/// whitelisted beforehand (limit L5, hostile hook H2). Inside the rehearsal's unlock the clone also BORROWS both tokens
/// from the PoolManager (`take`), and approves the hook for them, so hooks that pull tokens from the real actor behave
/// as in a real deposit (limit L10). Everything, borrow included, reverts with the rehearsal: no state persists.
///
/// Stated limit: a hook can still recognise "a minimal-proxy contract created in this same transaction". That is a
/// behaviour test of the caller kind, not an address whitelist, and it also catches many honest routers.
contract Rehearser is ExitRehearsal, IUnlockCallback {
    using CurrencyLibrary for Currency;

    error NotSimulator();
    error OnlyPoolManager();
    error NotSimulating();

    IPoolManager internal immutable PM;
    IPositionManager internal immutable POSM;
    address internal immutable SIM; // the simulator that deployed this implementation: the only caller of `rehearse`
    uint256 internal constant MAX_BORROW = 1e30;

    constructor(IPoolManager pm_, IPositionManager posm_, uint256 maxGasPerPhase_)
        ExitRehearsal(maxGasPerPhase_, ExitMath(address(0)))
    {
        PM = pm_;
        POSM = posm_;
        SIM = msg.sender;
    }

    receive() external payable {}

    function _pm() internal view override returns (IPoolManager) {
        return PM;
    }

    function _posm() internal view override returns (IPositionManager) {
        return POSM;
    }

    function rehearse(RehearseParams calldata p, Path path, ExitPath exitPath) external returns (ExitReport memory) {
        if (msg.sender != SIM) revert NotSimulator();
        return _rehearse(p, path, exitPath);
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(PM)) revert OnlyPoolManager();
        if (!_isRehearsing()) revert NotSimulating();
        _rehearsalCallback(data);
    }

    function _fund(RehearseParams memory p) internal override {
        _borrow(p.key.currency0, address(p.key.hooks));
        _borrow(p.key.currency1, address(p.key.hooks));
    }

    /// @dev Best effort: a token that can't be taken or approved just stays unfunded (the rehearsal still runs).
    function _borrow(Currency c, address hook) private {
        uint256 bal = c.isAddressZero() ? address(PM).balance : _balanceOf(Currency.unwrap(c), address(PM));
        uint256 amt = bal < MAX_BORROW ? bal : MAX_BORROW;
        if (amt == 0) return;
        try PM.take(c, address(this), amt) {} catch {
            return;
        }
        if (!c.isAddressZero()) {
            (bool ok,) = Currency.unwrap(c).call(abi.encodeWithSignature("approve(address,uint256)", hook, type(uint256).max));
            ok; // a token that refuses approval is just not pullable
        }
    }

    function _balanceOf(address token, address who) private view returns (uint256 b) {
        (bool ok, bytes memory ret) = token.staticcall(abi.encodeWithSignature("balanceOf(address)", who));
        if (ok && ret.length >= 32) b = abi.decode(ret, (uint256));
    }
}
