// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

/**
 * @title AegoraRegistry
 * @notice Anchors agent/provider/policy references, status, and hard-limit commitments.
 * @dev Sensitive payloads stay off-chain. A policy hash alone does not enforce spending;
 *      settlement must still pass AegoraPaymentManager (ADR-0010).
 */
contract AegoraRegistry is AccessControl, Pausable {
    bytes32 public constant REGISTRAR_ROLE = keccak256("REGISTRAR_ROLE");
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");

    enum EntityStatus {
        None,
        Active,
        Paused,
        Revoked
    }

    struct AgentRecord {
        EntityStatus status;
        uint256 hardLimitBaseUnits;
        bytes32 metadataHash;
    }

    struct ProviderRecord {
        EntityStatus status;
        address payTo;
        bytes32 metadataHash;
    }

    struct PolicyAnchor {
        bytes32 policyHash;
        uint64 version;
        bool exists;
        uint64 expiresAt;
        bool revoked;
    }

    struct Receipt {
        bytes32 receiptHash;
        uint64 anchoredAt;
        address anchoredBy;
    }

    mapping(bytes32 agentId => AgentRecord) private _agents;
    mapping(bytes32 providerId => ProviderRecord) private _providers;
    mapping(bytes32 agentId => PolicyAnchor) private _policies;
    mapping(bytes32 evidenceHash => bool) private _evidence;
    mapping(bytes32 receiptKey => Receipt) private _receipts;

    event AgentRegistered(bytes32 indexed agentId, uint256 hardLimitBaseUnits, bytes32 metadataHash);
    event AgentStatusUpdated(bytes32 indexed agentId, EntityStatus status);
    event AgentHardLimitUpdated(bytes32 indexed agentId, uint256 hardLimitBaseUnits);
    event ProviderRegistered(bytes32 indexed providerId, address payTo, bytes32 metadataHash);
    event ProviderStatusUpdated(bytes32 indexed providerId, EntityStatus status);
    event ProviderPayToUpdated(bytes32 indexed providerId, address payTo);
    event PolicyAnchored(bytes32 indexed agentId, bytes32 policyHash, uint64 version);
    event PolicyRevoked(bytes32 indexed agentId, bytes32 policyHash, uint64 version);
    event PolicyExpirySet(bytes32 indexed agentId, uint64 version, uint64 expiresAt);
    event EvidenceAnchored(bytes32 indexed evidenceHash);
    event ReceiptAnchored(
        bytes32 indexed receiptKey,
        bytes32 indexed receiptHash,
        uint64 anchoredAt,
        address indexed anchoredBy
    );

    constructor(address admin) {
        require(admin != address(0), "Registry: zero admin");
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _grantRole(REGISTRAR_ROLE, admin);
        _grantRole(PAUSER_ROLE, admin);
    }

    function pause() external onlyRole(PAUSER_ROLE) {
        _pause();
    }

    function unpause() external onlyRole(PAUSER_ROLE) {
        _unpause();
    }

    function registerAgent(
        bytes32 agentId,
        uint256 hardLimitBaseUnits,
        bytes32 metadataHash
    ) external onlyRole(REGISTRAR_ROLE) whenNotPaused {
        require(agentId != bytes32(0), "Registry: zero agent");
        require(_agents[agentId].status == EntityStatus.None, "Registry: agent exists");
        _agents[agentId] = AgentRecord({
            status: EntityStatus.Active,
            hardLimitBaseUnits: hardLimitBaseUnits,
            metadataHash: metadataHash
        });
        emit AgentRegistered(agentId, hardLimitBaseUnits, metadataHash);
    }

    function setAgentStatus(
        bytes32 agentId,
        EntityStatus status
    ) external onlyRole(REGISTRAR_ROLE) whenNotPaused {
        AgentRecord storage agent = _agents[agentId];
        require(agent.status != EntityStatus.None, "Registry: unknown agent");
        require(
            status == EntityStatus.Active ||
                status == EntityStatus.Paused ||
                status == EntityStatus.Revoked,
            "Registry: bad status"
        );
        require(agent.status != EntityStatus.Revoked, "Registry: revoked");
        agent.status = status;
        emit AgentStatusUpdated(agentId, status);
    }

    function setAgentHardLimit(
        bytes32 agentId,
        uint256 hardLimitBaseUnits
    ) external onlyRole(REGISTRAR_ROLE) whenNotPaused {
        AgentRecord storage agent = _agents[agentId];
        require(agent.status != EntityStatus.None, "Registry: unknown agent");
        require(agent.status != EntityStatus.Revoked, "Registry: revoked");
        agent.hardLimitBaseUnits = hardLimitBaseUnits;
        emit AgentHardLimitUpdated(agentId, hardLimitBaseUnits);
    }

    function registerProvider(
        bytes32 providerId,
        address payTo,
        bytes32 metadataHash
    ) external onlyRole(REGISTRAR_ROLE) whenNotPaused {
        require(providerId != bytes32(0), "Registry: zero provider");
        require(payTo != address(0), "Registry: zero payTo");
        require(_providers[providerId].status == EntityStatus.None, "Registry: provider exists");
        _providers[providerId] = ProviderRecord({
            status: EntityStatus.Active,
            payTo: payTo,
            metadataHash: metadataHash
        });
        emit ProviderRegistered(providerId, payTo, metadataHash);
    }

    function setProviderStatus(
        bytes32 providerId,
        EntityStatus status
    ) external onlyRole(REGISTRAR_ROLE) whenNotPaused {
        ProviderRecord storage provider = _providers[providerId];
        require(provider.status != EntityStatus.None, "Registry: unknown provider");
        require(
            status == EntityStatus.Active ||
                status == EntityStatus.Paused ||
                status == EntityStatus.Revoked,
            "Registry: bad status"
        );
        require(provider.status != EntityStatus.Revoked, "Registry: revoked");
        provider.status = status;
        emit ProviderStatusUpdated(providerId, status);
    }

    function setProviderPayTo(
        bytes32 providerId,
        address payTo
    ) external onlyRole(REGISTRAR_ROLE) whenNotPaused {
        require(payTo != address(0), "Registry: zero payTo");
        ProviderRecord storage provider = _providers[providerId];
        require(provider.status != EntityStatus.None, "Registry: unknown provider");
        require(provider.status != EntityStatus.Revoked, "Registry: revoked");
        provider.payTo = payTo;
        emit ProviderPayToUpdated(providerId, payTo);
    }

    function anchorPolicy(
        bytes32 agentId,
        bytes32 policyHash,
        uint64 version
    ) external onlyRole(REGISTRAR_ROLE) whenNotPaused {
        require(_agents[agentId].status != EntityStatus.None, "Registry: unknown agent");
        require(_agents[agentId].status != EntityStatus.Revoked, "Registry: revoked");
        require(policyHash != bytes32(0), "Registry: zero policy hash");
        require(version > 0, "Registry: bad version");
        PolicyAnchor storage current = _policies[agentId];
        if (current.exists) {
            require(version > current.version, "Registry: version not increasing");
        }
        _policies[agentId] = PolicyAnchor({
            policyHash: policyHash,
            version: version,
            exists: true,
            expiresAt: 0,
            revoked: false
        });
        emit PolicyAnchored(agentId, policyHash, version);
    }

    function revokePolicy(bytes32 agentId) external onlyRole(REGISTRAR_ROLE) whenNotPaused {
        PolicyAnchor storage policy = _policies[agentId];
        require(policy.exists, "Registry: policy not found");
        require(!policy.revoked, "Registry: policy revoked");
        policy.revoked = true;
        emit PolicyRevoked(agentId, policy.policyHash, policy.version);
    }

    function setPolicyExpiry(
        bytes32 agentId,
        uint64 expiresAt
    ) external onlyRole(REGISTRAR_ROLE) whenNotPaused {
        PolicyAnchor storage policy = _policies[agentId];
        require(policy.exists, "Registry: policy not found");
        require(!policy.revoked, "Registry: policy revoked");
        require(expiresAt == 0 || expiresAt > block.timestamp, "Registry: policy expiry in past");
        policy.expiresAt = expiresAt;
        emit PolicyExpirySet(agentId, policy.version, expiresAt);
    }

    function anchorEvidence(bytes32 evidenceHash) external onlyRole(REGISTRAR_ROLE) whenNotPaused {
        require(evidenceHash != bytes32(0), "Registry: zero evidence");
        require(!_evidence[evidenceHash], "Registry: evidence exists");
        _evidence[evidenceHash] = true;
        emit EvidenceAnchored(evidenceHash);
    }

    /**
     * @notice Anchors receipt evidence under its payment identifier.
     * @dev By convention, receiptKey is the bytes32 paymentId used by
     *      AegoraPaymentManager and AegoraSpendVault. This is not enforced because
     *      the Registry does not know the PaymentManager, which would create a
     *      circular dependency.
     */
    function anchorReceipt(
        bytes32 receiptKey,
        bytes32 receiptHash
    ) external onlyRole(REGISTRAR_ROLE) whenNotPaused {
        require(receiptKey != bytes32(0), "Registry: zero receipt key");
        require(receiptHash != bytes32(0), "Registry: zero evidence");
        require(_receipts[receiptKey].receiptHash == bytes32(0), "Registry: receipt key exists");
        require(!_evidence[receiptHash], "Registry: evidence exists");

        uint64 anchoredAt = uint64(block.timestamp);
        _receipts[receiptKey] = Receipt({
            receiptHash: receiptHash,
            anchoredAt: anchoredAt,
            anchoredBy: msg.sender
        });
        _evidence[receiptHash] = true;
        emit ReceiptAnchored(receiptKey, receiptHash, anchoredAt, msg.sender);
    }

    function receiptExists(bytes32 receiptKey) external view returns (bool) {
        return _receipts[receiptKey].receiptHash != bytes32(0);
    }

    function getReceipt(bytes32 receiptKey) external view returns (Receipt memory) {
        return _receipts[receiptKey];
    }

    function getAgent(bytes32 agentId) external view returns (AgentRecord memory) {
        return _agents[agentId];
    }

    function getProvider(bytes32 providerId) external view returns (ProviderRecord memory) {
        return _providers[providerId];
    }

    function getPolicy(bytes32 agentId) external view returns (PolicyAnchor memory) {
        return _policies[agentId];
    }

    function isPolicyActive(bytes32 agentId) external view returns (bool) {
        PolicyAnchor storage policy = _policies[agentId];
        return
            policy.exists &&
            !policy.revoked &&
            (policy.expiresAt == 0 || block.timestamp <= policy.expiresAt);
    }

    function getActivePolicy(bytes32 agentId) external view returns (PolicyAnchor memory) {
        PolicyAnchor storage policy = _policies[agentId];
        require(
            policy.exists &&
                !policy.revoked &&
                (policy.expiresAt == 0 || block.timestamp <= policy.expiresAt),
            "Registry: no active policy"
        );
        return policy;
    }

    function hasEvidence(bytes32 evidenceHash) external view returns (bool) {
        return _evidence[evidenceHash];
    }

    /// @dev Convenience view; no contract in this system uses it.
    function isAgentSpendable(bytes32 agentId) external view returns (bool) {
        return _agents[agentId].status == EntityStatus.Active;
    }
}
