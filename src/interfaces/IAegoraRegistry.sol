// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

interface IAegoraRegistry {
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

    function getAgent(bytes32 agentId) external view returns (AgentRecord memory);
    function getAgentAssetLimit(bytes32 agentId, address asset) external view returns (AgentAssetLimit memory);
    function getProvider(bytes32 workspaceId, bytes32 providerId) external view returns (ProviderRecord memory);
    function getPolicy(bytes32 agentId) external view returns (PolicyAnchor memory);
    function isPolicyActive(bytes32 agentId) external view returns (bool);
    function isAssetAllowed(address asset) external view returns (bool);
    function isHookAllowed(address hook) external view returns (bool);
    function isWorkspaceApprover(bytes32 workspaceId, address approver) external view returns (bool);
    function getWorkspaceApprovalThreshold(bytes32 workspaceId) external view returns (uint8);
}
