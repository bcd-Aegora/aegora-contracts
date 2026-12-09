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

    event AssetAllowlistUpdated(address indexed asset, bool allowed);
    event HookAllowlistUpdated(address indexed hook, bool allowed);
    event AgentRegistered(bytes32 indexed agentId, bytes32 indexed workspaceId, bytes32 metadataHash);
    event AgentStatusChanged(bytes32 indexed agentId, EntityStatus from, EntityStatus to);
    event AgentAssetLimitsSet(
        bytes32 indexed agentId, address indexed asset, uint256 hardLimit, uint256 autonomousLimit
    );

    mapping(bytes32 agentId => AgentRecord) private _agents;
    mapping(bytes32 agentId => mapping(address asset => AgentAssetLimit)) private _limits;
    mapping(address asset => bool) private _allowedAssets;
    mapping(address hook => bool) private _allowedHooks;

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

    function getProvider(bytes32, bytes32) external pure returns (ProviderRecord memory p) {
        return p;
    }

    function getPolicy(bytes32) external pure returns (PolicyAnchor memory p) {
        return p;
    }

    function isPolicyActive(bytes32) external pure returns (bool) {
        return false;
    }

    function isWorkspaceApprover(bytes32, address) external pure returns (bool) {
        return false;
    }

    function getWorkspaceApprovalThreshold(bytes32) external pure returns (uint8) {
        return 0;
    }
}
