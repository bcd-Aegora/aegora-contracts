// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

interface IAegoraRegistry {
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

    function getAgent(bytes32 agentId) external view returns (AgentRecord memory);
    function getProvider(bytes32 providerId) external view returns (ProviderRecord memory);
    function getPolicy(bytes32 agentId) external view returns (PolicyAnchor memory);
}

/**
 * @title AegoraPaymentManager
 * @notice Records bound payment authorizations and prevents replay (ADR-0010).
 * @dev The controlled payment signer (SETTLER_ROLE) may mark an authorization consumed
 *      only when amount, payTo, asset, and agent match exactly. This contract does not
 *      hold funds or perform ERC-20 transfers.
 */
contract AegoraPaymentManager is AccessControl, Pausable {
    IAegoraRegistry public immutable registry;
    address public immutable settlementAsset;

    bytes32 public constant AUTHORIZER_ROLE = keccak256("AUTHORIZER_ROLE");
    bytes32 public constant SETTLER_ROLE = keccak256("SETTLER_ROLE");
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");

    enum AuthStatus {
        None,
        Authorized,
        Consumed,
        Revoked
    }

    struct Authorization {
        AuthStatus status;
        bytes32 agentId;
        bytes32 providerId;
        address payTo;
        address asset;
        uint256 amountBaseUnits;
        bytes32 policyHash;
        uint64 policyVersion;
        bytes32 approvalRef;
        uint64 expiresAt;
        uint256 chainId;
        uint64 consumedAt;
    }

    mapping(bytes32 paymentId => Authorization) private _authorizations;

    event AuthorizationRecorded(
        bytes32 indexed paymentId,
        bytes32 indexed agentId,
        address payTo,
        address asset,
        uint256 amountBaseUnits,
        bytes32 policyHash,
        uint64 policyVersion,
        bytes32 approvalRef,
        uint64 expiresAt,
        bytes32 providerId,
        uint256 chainId
    );
    event AuthorizationConsumed(bytes32 indexed paymentId, address indexed settler, uint64 consumedAt);
    event AuthorizationRevoked(bytes32 indexed paymentId);

    constructor(address admin, address registryAddress, address settlementAssetAddress) {
        require(admin != address(0), "PaymentManager: zero admin");
        require(registryAddress != address(0), "PaymentManager: zero registry");
        require(settlementAssetAddress != address(0), "PaymentManager: zero settlement asset");
        registry = IAegoraRegistry(registryAddress);
        settlementAsset = settlementAssetAddress;
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _grantRole(AUTHORIZER_ROLE, admin);
        _grantRole(SETTLER_ROLE, admin);
        _grantRole(PAUSER_ROLE, admin);
    }

    function pause() external onlyRole(PAUSER_ROLE) {
        _pause();
    }

    function unpause() external onlyRole(PAUSER_ROLE) {
        _unpause();
    }

    /**
     * @notice Record a bound authorization. `paymentId` is the unique nonce / payment id.
     */
    function authorize(
        bytes32 paymentId,
        bytes32 agentId,
        bytes32 providerId,
        address payTo,
        address asset,
        uint256 amountBaseUnits,
        bytes32 policyHash,
        uint64 policyVersion,
        bytes32 approvalRef,
        uint64 expiresAt
    ) external onlyRole(AUTHORIZER_ROLE) whenNotPaused {
        require(paymentId != bytes32(0), "PaymentManager: zero paymentId");
        require(agentId != bytes32(0), "PaymentManager: zero agentId");
        require(providerId != bytes32(0), "PaymentManager: zero providerId");
        require(payTo != address(0), "PaymentManager: zero payTo");
        require(asset != address(0), "PaymentManager: zero asset");
        require(amountBaseUnits > 0, "PaymentManager: zero amount");
        require(policyHash != bytes32(0), "PaymentManager: zero policyHash");
        require(policyVersion > 0, "PaymentManager: bad policyVersion");
        require(expiresAt > block.timestamp, "PaymentManager: already expired");
        require(
            _authorizations[paymentId].status == AuthStatus.None,
            "PaymentManager: paymentId used"
        );

        IAegoraRegistry.AgentRecord memory agent = registry.getAgent(agentId);
        require(agent.status == IAegoraRegistry.EntityStatus.Active, "PaymentManager: agent not active");

        IAegoraRegistry.ProviderRecord memory provider = registry.getProvider(providerId);
        require(provider.status == IAegoraRegistry.EntityStatus.Active, "PaymentManager: provider not active");
        require(payTo == provider.payTo, "PaymentManager: payTo mismatch registry");
        require(asset == settlementAsset, "PaymentManager: wrong settlement asset");
        require(amountBaseUnits <= agent.hardLimitBaseUnits, "PaymentManager: hard limit exceeded");

        IAegoraRegistry.PolicyAnchor memory policy = registry.getPolicy(agentId);
        require(policy.exists, "PaymentManager: policy not anchored");
        require(policy.policyHash == policyHash, "PaymentManager: policy hash mismatch registry");
        require(policy.version == policyVersion, "PaymentManager: policy version mismatch registry");
        require(!policy.revoked, "PaymentManager: policy revoked");
        require(
            policy.expiresAt == 0 || block.timestamp <= policy.expiresAt,
            "PaymentManager: policy expired"
        );

        Authorization memory authorization;
        authorization.status = AuthStatus.Authorized;
        authorization.agentId = agentId;
        authorization.providerId = providerId;
        authorization.payTo = payTo;
        authorization.asset = asset;
        authorization.amountBaseUnits = amountBaseUnits;
        authorization.policyHash = policyHash;
        authorization.policyVersion = policyVersion;
        authorization.approvalRef = approvalRef;
        authorization.expiresAt = expiresAt;
        authorization.chainId = block.chainid;
        authorization.consumedAt = 0;
        _authorizations[paymentId] = authorization;

        emit AuthorizationRecorded(
            paymentId,
            agentId,
            payTo,
            asset,
            amountBaseUnits,
            policyHash,
            policyVersion,
            approvalRef,
            expiresAt,
            providerId,
            block.chainid
        );
    }

    /**
     * @notice Settler confirms exact bound fields and consumes the authorization (replay lock).
     */
    function consume(
        bytes32 paymentId,
        bytes32 agentId,
        address payTo,
        address asset,
        uint256 amountBaseUnits
    ) external onlyRole(SETTLER_ROLE) whenNotPaused {
        Authorization storage auth = _authorizations[paymentId];
        require(auth.status == AuthStatus.Authorized, "PaymentManager: not authorized");
        require(block.timestamp <= auth.expiresAt, "PaymentManager: expired");
        require(block.chainid == auth.chainId, "PaymentManager: chain mismatch");
        require(auth.agentId == agentId, "PaymentManager: agent mismatch");
        require(auth.payTo == payTo, "PaymentManager: payTo mismatch");
        require(auth.asset == asset, "PaymentManager: asset mismatch");
        require(auth.amountBaseUnits == amountBaseUnits, "PaymentManager: amount mismatch");

        IAegoraRegistry.AgentRecord memory agent = registry.getAgent(auth.agentId);
        require(agent.status == IAegoraRegistry.EntityStatus.Active, "PaymentManager: agent not active");

        IAegoraRegistry.ProviderRecord memory provider = registry.getProvider(auth.providerId);
        require(provider.status == IAegoraRegistry.EntityStatus.Active, "PaymentManager: provider not active");
        require(auth.payTo == provider.payTo, "PaymentManager: payTo mismatch registry");

        IAegoraRegistry.PolicyAnchor memory policy = registry.getPolicy(auth.agentId);
        require(policy.exists, "PaymentManager: policy not anchored");
        require(policy.policyHash == auth.policyHash, "PaymentManager: policy hash mismatch registry");
        require(policy.version == auth.policyVersion, "PaymentManager: policy version mismatch registry");
        require(!policy.revoked, "PaymentManager: policy revoked");
        require(
            policy.expiresAt == 0 || block.timestamp <= policy.expiresAt,
            "PaymentManager: policy expired"
        );
        require(auth.amountBaseUnits <= agent.hardLimitBaseUnits, "PaymentManager: hard limit exceeded");

        auth.status = AuthStatus.Consumed;
        auth.consumedAt = uint64(block.timestamp);
        emit AuthorizationConsumed(paymentId, msg.sender, auth.consumedAt);
    }

    function revoke(bytes32 paymentId) external onlyRole(AUTHORIZER_ROLE) whenNotPaused {
        Authorization storage auth = _authorizations[paymentId];
        require(auth.status == AuthStatus.Authorized, "PaymentManager: not authorized");
        auth.status = AuthStatus.Revoked;
        emit AuthorizationRevoked(paymentId);
    }

    function getAuthorization(bytes32 paymentId) external view returns (Authorization memory) {
        return _authorizations[paymentId];
    }

    /**
     * @notice View helper for off-chain controlled signer pre-checks.
     */
    function isReadyForSettlement(
        bytes32 paymentId,
        bytes32 agentId,
        address payTo,
        address asset,
        uint256 amountBaseUnits
    ) external view returns (bool) {
        Authorization storage auth = _authorizations[paymentId];
        if (
            auth.status != AuthStatus.Authorized ||
            block.timestamp > auth.expiresAt ||
            block.chainid != auth.chainId ||
            auth.agentId != agentId ||
            auth.payTo != payTo ||
            auth.asset != asset ||
            auth.amountBaseUnits != amountBaseUnits
        ) {
            return false;
        }

        IAegoraRegistry.AgentRecord memory agent = registry.getAgent(auth.agentId);
        if (agent.status != IAegoraRegistry.EntityStatus.Active) {
            return false;
        }

        IAegoraRegistry.ProviderRecord memory provider = registry.getProvider(auth.providerId);
        if (provider.status != IAegoraRegistry.EntityStatus.Active) {
            return false;
        }
        if (auth.payTo != provider.payTo) {
            return false;
        }

        IAegoraRegistry.PolicyAnchor memory policy = registry.getPolicy(auth.agentId);
        if (!policy.exists) {
            return false;
        }
        if (policy.policyHash != auth.policyHash || policy.version != auth.policyVersion) {
            return false;
        }
        if (policy.revoked || (policy.expiresAt != 0 && block.timestamp > policy.expiresAt)) {
            return false;
        }
        if (auth.amountBaseUnits > agent.hardLimitBaseUnits) {
            return false;
        }

        return true;
    }
}
