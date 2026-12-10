// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @notice Settlement authorization ledger: records bound payment intents and enforces single-use consumption.
///         `AegoraPaymentManager` implements this interface; only `SETTLER_ROLE` (the SpendVault) may call `consume`,
///         and consumption re-checks live registry state (fail-closed on pause, revocation, or binding mismatch).
interface IAegoraPaymentManager {
    /// @notice Lifecycle of a payment authorization slot.
    enum AuthStatus {
        None,
        Authorized,
        Consumed,
        Revoked
    }

    struct AuthorizationParams {
        bytes32 paymentId;
        bytes32 workspaceId;
        bytes32 agentId;
        bytes32 providerId;
        address payTo;
        address asset;
        uint256 amountBaseUnits;
        bytes32 policyHash;
        uint64 policyVersion;
        bytes32 requestFingerprint;
        bytes32 approvalRef;
        address hook;
        bytes32 hookDataHash;
        uint64 expiresAt;
        bool requiresApproval;
    }

    struct Authorization {
        AuthStatus status;
        bytes32 workspaceId;
        bytes32 agentId;
        bytes32 providerId;
        address payTo;
        address asset;
        uint256 amountBaseUnits;
        bytes32 policyHash;
        uint64 policyVersion;
        bytes32 requestFingerprint;
        bytes32 approvalRef;
        address hook;
        bytes32 hookDataHash;
        uint64 expiresAt;
        uint256 chainId;
        uint8 approverCount;
        uint64 consumedAt;
    }

    /// @notice Marks an authorization consumed after the vault has verified settlement bindings.
    /// @dev Reverts unless caller holds `SETTLER_ROLE`, contract is not paused, status is `Authorized`, expiry and
    ///      chain id match, all parameters equal the stored authorization, and registry live checks pass. Second call
    ///      for the same `paymentId` reverts (`NotAuthorized`).
    /// @param paymentId Unique payment intent id.
    /// @param agentId Must match the authorized agent.
    /// @param payTo Must match the authorized payout address.
    /// @param asset Must match the authorized ERC-20.
    /// @param amountBaseUnits Must match the authorized amount in base units.
    /// @param hook Must match the authorized settlement hook (zero for direct transfer).
    /// @param hookDataHash Must match the authorized hash of opaque hook calldata.
    function consume(
        bytes32 paymentId,
        bytes32 agentId,
        address payTo,
        address asset,
        uint256 amountBaseUnits,
        address hook,
        bytes32 hookDataHash
    ) external;
}
