// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @notice Minimal vault surface exposed to settlement hooks that return funds to agent balances.
/// @dev `AegoraSpendVault.refundFromHook` credits agent balances from hook-initiated transfers; callers must be an
///      allowlisted hook or a hook that has previously settled through the vault. Not paused-gated so refunds flow
///      during incidents; does not reset daily spend counters.
interface IAegoraSpendVault {
    /// @notice Pulls `amount` of `asset` from the caller (the hook) and credits `agentId`'s vault balance.
    /// @dev Reverts if the caller is not a permitted hook, amount is zero, transfer delivers zero net tokens, or the
    ///      agent is unknown in the registry.
    /// @param agentId Agent whose balance is credited.
    /// @param asset ERC-20 being refunded.
    /// @param amount Amount the hook attempts to transfer (fee-on-transfer tokens credit measured inbound only).
    function refundFromHook(bytes32 agentId, address asset, uint256 amount) external;
}
