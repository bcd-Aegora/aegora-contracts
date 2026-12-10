// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @notice Read-only governance surface for workspace agents, providers, anchored policies, spend limits, and
///         workspace approval configuration. `AegoraRegistry` is the canonical implementation: registrar-gated writes
///         pause on most mutations; revoked entities fail closed for downstream payment checks.
interface IAegoraRegistry {
    /// @notice Lifecycle of a registered agent or provider.
    enum EntityStatus {
        None,
        Active,
        Paused,
        Revoked
    }

    struct AgentRecord {
        bytes32 workspaceId;
        EntityStatus status;
        bytes32 metadataHash;
    }

    struct AgentAssetLimit {
        uint256 hardLimitBaseUnits;
        uint256 autonomousLimitBaseUnits;
        bool configured;
    }

    struct ProviderRecord {
        bytes32 workspaceId;
        EntityStatus status;
        address payTo;
        bytes32 metadataHash;
    }

    struct PolicyAnchor {
        bytes32 workspaceId;
        bytes32 policyHash;
        uint64 version;
        bool exists;
        uint64 expiresAt;
        bool revoked;
    }

    /// @notice Returns the agent record, including workspace and status (`None` if never registered).
    /// @param agentId Agent identifier in the workspace namespace.
    function getAgent(bytes32 agentId) external view returns (AgentRecord memory);

    /// @notice Returns per-asset spend limits for authorization. `configured` is false until limits are set.
    /// @param agentId Agent whose limits are queried.
    /// @param asset ERC-20 token address.
    function getAgentAssetLimit(bytes32 agentId, address asset) external view returns (AgentAssetLimit memory);

    /// @notice Returns a workspace provider's status and payout address.
    /// @param workspaceId Workspace scope for the provider.
    /// @param providerId Provider identifier within the workspace.
    function getProvider(bytes32 workspaceId, bytes32 providerId) external view returns (ProviderRecord memory);

    /// @notice Returns the latest anchored policy for an agent (existence, version, expiry, revocation).
    /// @param agentId Agent whose policy anchor is read.
    function getPolicy(bytes32 agentId) external view returns (PolicyAnchor memory);

    /// @notice Whether the agent has a non-revoked policy that is not past `expiresAt` (zero expiry means no time bound).
    /// @dev Uses wall-clock expiry with hour/day-scale TTLs; small validator timestamp drift does not flip the result.
    /// @param agentId Agent to evaluate.
    /// @return active True only when a policy exists, is not revoked, and is within its expiry window.
    function isPolicyActive(bytes32 agentId) external view returns (bool);

    /// @notice Whether deposits and authorizations may use this ERC-20 asset.
    /// @param asset Token address on the allowlist.
    function isAssetAllowed(address asset) external view returns (bool);

    /// @notice Whether settlement may route funds through this hook contract.
    /// @param hook Hook contract address.
    function isHookAllowed(address hook) external view returns (bool);

    /// @notice Whether `approver` may sign EIP-712 payment approvals for `workspaceId`.
    /// @param workspaceId Workspace whose approver set is queried.
    /// @param approver Signer address.
    function isWorkspaceApprover(bytes32 workspaceId, address approver) external view returns (bool);

    /// @notice Minimum number of distinct workspace approver signatures required on manual authorizations.
    /// @dev Zero threshold is treated as misconfiguration by `AegoraPaymentManager` (reverts on authorize).
    /// @param workspaceId Workspace whose m-of-n policy is read.
    function getWorkspaceApprovalThreshold(bytes32 workspaceId) external view returns (uint8);
}
