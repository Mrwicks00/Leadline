// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @notice Leadline's own declaration of the fee-quoter hook point a lending protocol (Revert's v4lend) calls for a
/// hooked v4 position. Written from the public function signature only (docs/CONTEXT.md, "Revert integration
/// point"); no Revert (BUSL) code is copied. `view` by design: it can only answer from something computed earlier.
interface IPositionFeeQuoter {
    /// @notice Fees the hook takes out of `grossFees0/1` accrued by position `tokenId`.
    /// @return owed0 The part of `grossFees0` owed to the hook.
    /// @return owed1 The part of `grossFees1` owed to the hook.
    function quoteProtocolFees(uint256 tokenId, uint128 grossFees0, uint128 grossFees1)
        external
        view
        returns (uint256 owed0, uint256 owed1);
}
