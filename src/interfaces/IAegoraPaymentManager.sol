// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

interface IAegoraPaymentManager {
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
