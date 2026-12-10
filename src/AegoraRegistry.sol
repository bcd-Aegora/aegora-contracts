// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IAegoraRegistry} from "./interfaces/IAegoraRegistry.sol";

/// @notice Governance state: workspace-scoped agents, providers, policies, limits, approvers, allowlists.
/// @dev Holds no funds and makes no external calls (spec §4.1).
contract AegoraRegistry is AccessControl, Pausable, IAegoraRegistry {
    bytes32 public constant REGISTRAR_ROLE = keccak256("REGISTRAR_ROLE");
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");

    error ZeroAddress();
    error ZeroId();
    error UnknownAgent(bytes32 agentId);
    error AgentAlreadyRegistered(bytes32 agentId);
    error AgentRevokedTerminal(bytes32 agentId);
    error InvalidStatusTransition(EntityStatus from, EntityStatus to);
    error AssetNotAllowed(address asset);
    error AutonomousAboveHardLimit(uint256 autonomous, uint256 hard);
    error ZeroPayTo();
    error UnknownProvider(bytes32 providerId);
    error ProviderAlreadyRegistered(bytes32 providerId);
    error ProviderRevokedTerminal(bytes32 providerId);
    error ZeroPolicyHash();
    error PolicyVersionNotIncreasing(uint64 last, uint64 next);
    error InvalidPolicyExpiry(uint64 expiresAt);
    error UnknownPolicy(bytes32 agentId);
    error PolicyIsRevoked(bytes32 agentId);
    error InvalidThreshold();

    event AssetAllowlistUpdated(address indexed asset, bool allowed);
    event HookAllowlistUpdated(address indexed hook, bool allowed);
    event AgentRegistered(bytes32 indexed agentId, bytes32 indexed workspaceId, bytes32 metadataHash);
    event AgentStatusChanged(bytes32 indexed agentId, EntityStatus from, EntityStatus to);
    event AgentAssetLimitsSet(
        bytes32 indexed agentId, address indexed asset, uint256 hardLimit, uint256 autonomousLimit
    );
    event ProviderRegistered(
        bytes32 indexed workspaceId, bytes32 indexed providerId, address payTo, bytes32 metadataHash
    );
    event ProviderStatusChanged(
        bytes32 indexed workspaceId, bytes32 indexed providerId, EntityStatus from, EntityStatus to
    );
    event ProviderPayToUpdated(
        bytes32 indexed workspaceId, bytes32 indexed providerId, address oldPayTo, address newPayTo
    );
    event PolicyAnchored(
        bytes32 indexed agentId, bytes32 indexed workspaceId, bytes32 policyHash, uint64 version, uint64 expiresAt
    );
    event PolicyExpiryChanged(bytes32 indexed agentId, uint64 expiresAt);
    event PolicyRevoked(bytes32 indexed agentId);
    event WorkspaceApproverSet(bytes32 indexed workspaceId, address indexed approver, bool active);
    event WorkspaceApprovalThresholdSet(bytes32 indexed workspaceId, uint8 threshold);

    mapping(bytes32 agentId => AgentRecord) private _agents;
    mapping(bytes32 agentId => mapping(address asset => AgentAssetLimit)) private _limits;
    mapping(address asset => bool) private _allowedAssets;
    mapping(address hook => bool) private _allowedHooks;
    mapping(bytes32 workspaceId => mapping(bytes32 providerId => ProviderRecord)) private _providers;
    mapping(bytes32 agentId => PolicyAnchor) private _policies;
    mapping(bytes32 workspaceId => mapping(address approver => bool)) private _workspaceApprovers;
    mapping(bytes32 workspaceId => uint8) private _approvalThresholds;

    constructor(address admin) {
        if (admin == address(0)) revert ZeroAddress();
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
    }

    function pause() external onlyRole(PAUSER_ROLE) {
        _pause();
    }

    function unpause() external onlyRole(PAUSER_ROLE) {
        _unpause();
    }

    // ---------------------------------------------------------------- allowlists

    function setAssetAllowed(address asset, bool allowed) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (asset == address(0)) revert ZeroAddress();
        _allowedAssets[asset] = allowed;
        emit AssetAllowlistUpdated(asset, allowed);
    }

    function setHookAllowed(address hook, bool allowed) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (hook == address(0)) revert ZeroAddress();
        _allowedHooks[hook] = allowed;
        emit HookAllowlistUpdated(hook, allowed);
    }

    // ---------------------------------------------------------------- agents

    function registerAgent(bytes32 workspaceId, bytes32 agentId, bytes32 metadataHash)
        external
        onlyRole(REGISTRAR_ROLE)
        whenNotPaused
    {
        if (workspaceId == bytes32(0) || agentId == bytes32(0)) revert ZeroId();
        if (_agents[agentId].status != EntityStatus.None) revert AgentAlreadyRegistered(agentId);
        _agents[agentId] =
            AgentRecord({workspaceId: workspaceId, status: EntityStatus.Active, metadataHash: metadataHash});
        emit AgentRegistered(agentId, workspaceId, metadataHash);
    }

    /// @dev Revocation is never paused-gated so the kill switch works during an incident (gap 8).
    function setAgentStatus(bytes32 agentId, EntityStatus next) external onlyRole(REGISTRAR_ROLE) {
        AgentRecord storage a = _agents[agentId];
        EntityStatus prev = a.status;
        if (prev == EntityStatus.None) revert UnknownAgent(agentId);
        if (prev == EntityStatus.Revoked) revert AgentRevokedTerminal(agentId);
        if (next == EntityStatus.None || next == prev) revert InvalidStatusTransition(prev, next);
        if (next != EntityStatus.Revoked && paused()) revert EnforcedPause();
        a.status = next;
        emit AgentStatusChanged(agentId, prev, next);
    }

    function setAgentAssetLimits(
        bytes32 agentId,
        address asset,
        uint256 hardLimitBaseUnits,
        uint256 autonomousLimitBaseUnits
    ) external onlyRole(REGISTRAR_ROLE) whenNotPaused {
        AgentRecord storage a = _agents[agentId];
        if (a.status == EntityStatus.None) revert UnknownAgent(agentId);
        if (a.status == EntityStatus.Revoked) revert AgentRevokedTerminal(agentId);
        if (!_allowedAssets[asset]) revert AssetNotAllowed(asset);
        if (autonomousLimitBaseUnits > hardLimitBaseUnits) {
            revert AutonomousAboveHardLimit(autonomousLimitBaseUnits, hardLimitBaseUnits);
        }
        _limits[agentId][asset] = AgentAssetLimit({
            hardLimitBaseUnits: hardLimitBaseUnits, autonomousLimitBaseUnits: autonomousLimitBaseUnits, configured: true
        });
        emit AgentAssetLimitsSet(agentId, asset, hardLimitBaseUnits, autonomousLimitBaseUnits);
    }

    // ---------------------------------------------------------------- providers

    function registerProvider(bytes32 workspaceId, bytes32 providerId, address payTo_, bytes32 metadataHash)
        external
        onlyRole(REGISTRAR_ROLE)
        whenNotPaused
    {
        if (workspaceId == bytes32(0) || providerId == bytes32(0)) revert ZeroId();
        if (payTo_ == address(0)) revert ZeroPayTo();
        if (_providers[workspaceId][providerId].status != EntityStatus.None) {
            revert ProviderAlreadyRegistered(providerId);
        }
        _providers[workspaceId][providerId] = ProviderRecord({
            workspaceId: workspaceId, status: EntityStatus.Active, payTo: payTo_, metadataHash: metadataHash
        });
        emit ProviderRegistered(workspaceId, providerId, payTo_, metadataHash);
    }

    /// @dev Revocation is never paused-gated (gap 8).
    function setProviderStatus(bytes32 workspaceId, bytes32 providerId, EntityStatus next)
        external
        onlyRole(REGISTRAR_ROLE)
    {
        ProviderRecord storage p = _providers[workspaceId][providerId];
        EntityStatus prev = p.status;
        if (prev == EntityStatus.None) revert UnknownProvider(providerId);
        if (prev == EntityStatus.Revoked) revert ProviderRevokedTerminal(providerId);
        if (next == EntityStatus.None || next == prev) revert InvalidStatusTransition(prev, next);
        if (next != EntityStatus.Revoked && paused()) revert EnforcedPause();
        p.status = next;
        emit ProviderStatusChanged(workspaceId, providerId, prev, next);
    }

    function setProviderPayTo(bytes32 workspaceId, bytes32 providerId, address newPayTo)
        external
        onlyRole(REGISTRAR_ROLE)
        whenNotPaused
    {
        ProviderRecord storage p = _providers[workspaceId][providerId];
        if (p.status == EntityStatus.None) revert UnknownProvider(providerId);
        if (p.status == EntityStatus.Revoked) revert ProviderRevokedTerminal(providerId);
        if (newPayTo == address(0)) revert ZeroPayTo();
        address old = p.payTo;
        p.payTo = newPayTo;
        emit ProviderPayToUpdated(workspaceId, providerId, old, newPayTo);
    }

    // ---------------------------------------------------------------- policies

    function anchorPolicy(bytes32 agentId, bytes32 policyHash, uint64 version, uint64 expiresAt)
        external
        onlyRole(REGISTRAR_ROLE)
        whenNotPaused
    {
        AgentRecord storage a = _agents[agentId];
        if (a.status == EntityStatus.None) revert UnknownAgent(agentId);
        if (a.status == EntityStatus.Revoked) revert AgentRevokedTerminal(agentId);
        if (policyHash == bytes32(0)) revert ZeroPolicyHash();
        PolicyAnchor storage p = _policies[agentId];
        if (_policies[agentId].revoked) revert PolicyIsRevoked(agentId);
        if (version <= p.version) revert PolicyVersionNotIncreasing(p.version, version);
        // Policy expiry windows are hours-to-days; ±seconds of validator timestamp skew does not change pass/fail.
        if (expiresAt != 0 && expiresAt <= block.timestamp) revert InvalidPolicyExpiry(expiresAt);
        _policies[agentId] = PolicyAnchor({
            workspaceId: a.workspaceId,
            policyHash: policyHash,
            version: version,
            exists: true,
            expiresAt: expiresAt,
            revoked: false
        });
        emit PolicyAnchored(agentId, a.workspaceId, policyHash, version, expiresAt);
    }

    function setPolicyExpiry(bytes32 agentId, uint64 expiresAt) external onlyRole(REGISTRAR_ROLE) whenNotPaused {
        PolicyAnchor storage p = _policies[agentId];
        if (!p.exists) revert UnknownPolicy(agentId);
        if (p.revoked) revert PolicyIsRevoked(agentId);
        // Policy expiry windows are hours-to-days; ±seconds of validator timestamp skew does not change pass/fail.
        if (expiresAt != 0 && expiresAt <= block.timestamp) revert InvalidPolicyExpiry(expiresAt);
        p.expiresAt = expiresAt;
        emit PolicyExpiryChanged(agentId, expiresAt);
    }

    /// @dev Revocation is never paused-gated (gap 8).
    function revokePolicy(bytes32 agentId) external onlyRole(REGISTRAR_ROLE) {
        PolicyAnchor storage p = _policies[agentId];
        if (!p.exists) revert UnknownPolicy(agentId);
        if (p.revoked) revert PolicyIsRevoked(agentId);
        p.revoked = true;
        emit PolicyRevoked(agentId);
    }

    // ---------------------------------------------------------------- workspace approvers

    function setWorkspaceApprover(bytes32 workspaceId, address approver, bool active)
        external
        onlyRole(REGISTRAR_ROLE)
        whenNotPaused
    {
        if (workspaceId == bytes32(0)) revert ZeroId();
        if (approver == address(0)) revert ZeroAddress();
        _workspaceApprovers[workspaceId][approver] = active;
        emit WorkspaceApproverSet(workspaceId, approver, active);
    }

    function setWorkspaceApprovalThreshold(bytes32 workspaceId, uint8 threshold)
        external
        onlyRole(REGISTRAR_ROLE)
        whenNotPaused
    {
        if (workspaceId == bytes32(0)) revert ZeroId();
        if (threshold == 0) revert InvalidThreshold();
        _approvalThresholds[workspaceId] = threshold;
        emit WorkspaceApprovalThresholdSet(workspaceId, threshold);
    }

    // ---------------------------------------------------------------- views

    function getAgent(bytes32 agentId) external view returns (AgentRecord memory) {
        return _agents[agentId];
    }

    function getAgentAssetLimit(bytes32 agentId, address asset) external view returns (AgentAssetLimit memory) {
        return _limits[agentId][asset];
    }

    function isAssetAllowed(address asset) external view returns (bool) {
        return _allowedAssets[asset];
    }

    function isHookAllowed(address hook) external view returns (bool) {
        return _allowedHooks[hook];
    }

    function getProvider(bytes32 workspaceId, bytes32 providerId) external view returns (ProviderRecord memory) {
        return _providers[workspaceId][providerId];
    }

    function getPolicy(bytes32 agentId) external view returns (PolicyAnchor memory) {
        return _policies[agentId];
    }

    function isPolicyActive(bytes32 agentId) external view returns (bool) {
        PolicyAnchor storage p = _policies[agentId];
        if (!p.exists || p.revoked) return false;
        // Policy expiry windows are hours-to-days; ±seconds of validator timestamp skew does not change pass/fail.
        return p.expiresAt == 0 || block.timestamp <= p.expiresAt;
    }

    function isWorkspaceApprover(bytes32 workspaceId, address approver) external view returns (bool) {
        return _workspaceApprovers[workspaceId][approver];
    }

    function getWorkspaceApprovalThreshold(bytes32 workspaceId) external view returns (uint8) {
        return _approvalThresholds[workspaceId];
    }
}
