// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @notice Callback invoked by `AegoraSpendVault` after tokens have been transferred to the hook for a consumed payment.
/// @dev Implementations must assume only the vault calls this entrypoint; escrow hooks additionally pause-gate and
///      revert on duplicate `paymentId`. Calldata in `hookData` is hook-specific and was pre-committed via
///      `hookDataHash` at authorization time.
interface IAegoraSettlementHook {
    /// @notice Receives settlement proceeds and runs hook-specific logic (for example escrow funding).
    /// @param paymentId Payment intent id from the authorization ledger.
    /// @param workspaceId Workspace scope for the payment.
    /// @param agentId Spending agent id.
    /// @param payTo Provider payout address bound at authorization.
    /// @param asset ERC-20 token settled to the hook.
    /// @param amount Token amount received by the hook (post vault transfer; may differ under fee-on-transfer tokens).
    /// @param hookData Opaque payload whose keccak256 was bound as `hookDataHash` when the payment was authorized.
    function onSettled(
        bytes32 paymentId,
        bytes32 workspaceId,
        bytes32 agentId,
        address payTo,
        address asset,
        uint256 amount,
        bytes calldata hookData
    ) external;
}
