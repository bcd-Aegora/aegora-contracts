// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {IAegoraRegistry} from "./interfaces/IAegoraRegistry.sol";
import {IAegoraPaymentManager} from "./interfaces/IAegoraPaymentManager.sol";

/// @notice Records bound payment authorizations, verifies m-of-n EIP-712 workspace approvals,
///         and enforces single-use consumption with live Registry re-checks (spec §4.3).
/// @dev Holds no funds. Only SETTLER_ROLE (the SpendVault) can consume.
contract AegoraPaymentManager is AccessControl, Pausable, EIP712, IAegoraPaymentManager {
    bytes32 public constant AUTHORIZER_ROLE = keccak256("AUTHORIZER_ROLE");
    bytes32 public constant SETTLER_ROLE = keccak256("SETTLER_ROLE");
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");

    /// @dev Locked by spec §4.3. Do not change without a new ADR.
    bytes32 public constant PAYMENT_APPROVAL_TYPEHASH = keccak256(
        "PaymentApproval(bytes32 paymentId,bytes32 workspaceId,bytes32 agentId,bytes32 providerId,address payTo,address asset,uint256 amountBaseUnits,bytes32 policyHash,uint64 policyVersion,bytes32 requestFingerprint,address hook,bytes32 hookDataHash,uint64 expiresAt)"
    );

    uint256 public constant MAX_APPROVERS = 16;

    IAegoraRegistry public immutable registry;

    error ZeroAddress();
    error ZeroId();
    error ZeroAmount();
    error AlreadyExpired(uint64 expiresAt);
    error PaymentIdAlreadyUsed(bytes32 paymentId);
    error LimitNotConfigured();
    error HardLimitExceeded(uint256 amount, uint256 hardLimit);
    error ApprovalsRequired(uint256 threshold, uint256 provided);
    error ApprovalPolicyMissing(bytes32 workspaceId);
    error TooManyApprovals();
    error UnexpectedApprovals();
    error ApproverOrderInvalid(address signer);
    error ApproverLengthMismatch();
    error InvalidApproverSignature(address signer);
    error NotWorkspaceApprover(address signer);
    error NotAuthorized(bytes32 paymentId);
    error AuthorizationExpired(bytes32 paymentId);
    error ChainMismatch();
    error BindingMismatch(bytes32 paymentId);
    error AgentNotActive(bytes32 agentId);
    error ProviderNotActive(bytes32 providerId);
    error PayToMismatch(bytes32 providerId);
    error AssetNotAllowed(address asset);
    error HookNotAllowed(address hook);
    error HookDataHashMismatch();
    error PolicyNotLive(bytes32 agentId);
    error PolicyMismatch(bytes32 agentId);
    error WorkspaceMismatch(bytes32 agentId);
    error NoRevokeRole();

    event AuthorizationRecorded(
        bytes32 indexed paymentId,
        bytes32 indexed workspaceId,
        bytes32 indexed agentId,
        bytes32 providerId,
        address payTo,
        address asset,
        uint256 amountBaseUnits,
        bytes32 policyHash,
        uint64 policyVersion,
        bytes32 requestFingerprint,
        bytes32 approvalRef,
        address hook,
        bytes32 hookDataHash,
        uint64 expiresAt,
        uint8 approverCount,
        uint256 chainId
    );
    event AuthorizationConsumed(bytes32 indexed paymentId, address indexed settler, uint64 consumedAt);
    event AuthorizationRevoked(bytes32 indexed paymentId, address indexed by);

    mapping(bytes32 paymentId => Authorization) private _authorizations;

    constructor(address admin, address registry_) EIP712("AegoraPaymentManager", "2") {
        if (admin == address(0) || registry_ == address(0)) revert ZeroAddress();
        registry = IAegoraRegistry(registry_);
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
    }

    /// @notice Emergency stop. PAUSER_ROLE only.
    function pause() external onlyRole(PAUSER_ROLE) {
        _pause();
    }

    /// @notice Lifts the emergency stop. PAUSER_ROLE only.
    function unpause() external onlyRole(PAUSER_ROLE) {
        _unpause();
    }

    // ------------------------------------------------------------ authorize

    /// @notice Step 1 of a payment: records an authorization for exactly these terms. AUTHORIZER_ROLE only.
    /// @dev Above the agent's autonomous limit, or when `requiresApproval` is set, the workspace threshold of
    ///      approver signatures is checked here on chain. Otherwise no signatures may be passed.
    ///      Moves no money: the SpendVault does that later through `consume`.
    function authorize(AuthorizationParams calldata p, bytes[] calldata approverSignatures)
        external
        onlyRole(AUTHORIZER_ROLE)
        whenNotPaused
    {
        bool mustVerify = _validateAuthorizeParams(p);
        uint8 approverCount = 0;
        if (mustVerify) {
            approverCount = _verifyApprovals(p, approverSignatures);
        } else if (approverSignatures.length != 0) {
            revert UnexpectedApprovals();
        }
        _recordAuthorization(p, approverCount);
    }

    /// @notice Authorizes a payment with explicit approver addresses, supporting both EOA and ERC-1271 smart-wallet signers.
    /// @dev Approvers must be ordered by strictly ascending address.
    function authorizeWithApprovers(
        AuthorizationParams calldata p,
        address[] calldata approvers,
        bytes[] calldata approverSignatures
    ) external onlyRole(AUTHORIZER_ROLE) whenNotPaused {
        if (approvers.length != approverSignatures.length) {
            revert ApproverLengthMismatch();
        }
        bool mustVerify = _validateAuthorizeParams(p);
        uint8 approverCount = 0;
        if (mustVerify) {
            approverCount = _verifyApprovalsWithSigners(p, approvers, approverSignatures);
        } else if (approvers.length != 0) {
            revert UnexpectedApprovals();
        }
        _recordAuthorization(p, approverCount);
    }

    /// @dev Checks inputs, live Registry state and the hard limit, and decides whether signatures are needed.
    function _validateAuthorizeParams(AuthorizationParams calldata p) internal view returns (bool mustVerify) {
        if (p.paymentId == bytes32(0) || p.workspaceId == bytes32(0) || p.agentId == bytes32(0)) {
            revert ZeroId();
        }
        if (p.providerId == bytes32(0) || p.policyHash == bytes32(0) || p.requestFingerprint == bytes32(0)) {
            revert ZeroId();
        }
        if (p.payTo == address(0) || p.asset == address(0)) revert ZeroAddress();
        if (p.amountBaseUnits == 0) revert ZeroAmount();
        if (p.expiresAt <= block.timestamp) revert AlreadyExpired(p.expiresAt);
        if (_authorizations[p.paymentId].status != AuthStatus.None) revert PaymentIdAlreadyUsed(p.paymentId);

        _checkLive(
            p.workspaceId,
            p.agentId,
            p.providerId,
            p.payTo,
            p.asset,
            p.hook,
            p.hookDataHash,
            p.policyHash,
            p.policyVersion,
            p.amountBaseUnits
        );

        IAegoraRegistry.AgentAssetLimit memory limit = registry.getAgentAssetLimit(p.agentId, p.asset);
        if (!limit.configured) revert LimitNotConfigured();
        if (p.amountBaseUnits > limit.hardLimitBaseUnits) {
            revert HardLimitExceeded(p.amountBaseUnits, limit.hardLimitBaseUnits);
        }

        mustVerify = p.requiresApproval || p.amountBaseUnits > limit.autonomousLimitBaseUnits;
    }

    /// @dev Stores the authorization with the current chain id and emits it for indexers.
    function _recordAuthorization(AuthorizationParams calldata p, uint8 approverCount) internal {
        _authorizations[p.paymentId] = Authorization({
            status: AuthStatus.Authorized,
            workspaceId: p.workspaceId,
            agentId: p.agentId,
            providerId: p.providerId,
            payTo: p.payTo,
            asset: p.asset,
            amountBaseUnits: p.amountBaseUnits,
            policyHash: p.policyHash,
            policyVersion: p.policyVersion,
            requestFingerprint: p.requestFingerprint,
            approvalRef: p.approvalRef,
            hook: p.hook,
            hookDataHash: p.hookDataHash,
            expiresAt: p.expiresAt,
            chainId: block.chainid,
            approverCount: approverCount,
            consumedAt: 0
        });

        emit AuthorizationRecorded(
            p.paymentId,
            p.workspaceId,
            p.agentId,
            p.providerId,
            p.payTo,
            p.asset,
            p.amountBaseUnits,
            p.policyHash,
            p.policyVersion,
            p.requestFingerprint,
            p.approvalRef,
            p.hook,
            p.hookDataHash,
            p.expiresAt,
            approverCount,
            block.chainid
        );
    }

    // ------------------------------------------------------------ EIP-712 approvals

    /// @notice The EIP-712 digest an approver signs. It covers the recipient, asset, amount and policy, so a
    ///         signature cannot be reused for different terms, another chain or another deployment.
    function hashPaymentApproval(AuthorizationParams calldata p) public view returns (bytes32) {
        return _hashTypedDataV4(
            keccak256(
                abi.encode(
                    PAYMENT_APPROVAL_TYPEHASH,
                    p.paymentId,
                    p.workspaceId,
                    p.agentId,
                    p.providerId,
                    p.payTo,
                    p.asset,
                    p.amountBaseUnits,
                    p.policyHash,
                    p.policyVersion,
                    p.requestFingerprint,
                    p.hook,
                    p.hookDataHash,
                    p.expiresAt
                )
            )
        );
    }

    /// @dev Signatures must be ordered by strictly ascending signer address. Strict ordering also rejects duplicates.
    function _verifyApprovals(AuthorizationParams calldata p, bytes[] calldata sigs) internal view returns (uint8) {
        uint256 threshold = registry.getWorkspaceApprovalThreshold(p.workspaceId);
        if (threshold == 0) revert ApprovalPolicyMissing(p.workspaceId);
        if (sigs.length < threshold) revert ApprovalsRequired(threshold, sigs.length);
        if (sigs.length > MAX_APPROVERS) revert TooManyApprovals();

        bytes32 digest = hashPaymentApproval(p);
        address last = address(0);
        for (uint256 i; i < sigs.length; ++i) {
            address signer = ECDSA.recover(digest, sigs[i]);
            if (signer <= last) revert ApproverOrderInvalid(signer);
            if (!registry.isWorkspaceApprover(p.workspaceId, signer)) revert NotWorkspaceApprover(signer);
            last = signer;
        }
        return uint8(sigs.length);
    }

    /// @dev Verifies EOA or ERC-1271 smart-wallet signatures. Approvers must be strictly ascending.
    function _verifyApprovalsWithSigners(
        AuthorizationParams calldata p,
        address[] calldata approvers,
        bytes[] calldata sigs
    ) internal view returns (uint8) {
        uint256 threshold = registry.getWorkspaceApprovalThreshold(p.workspaceId);
        if (threshold == 0) revert ApprovalPolicyMissing(p.workspaceId);
        if (approvers.length < threshold) revert ApprovalsRequired(threshold, approvers.length);
        if (approvers.length > MAX_APPROVERS) revert TooManyApprovals();

        bytes32 digest = hashPaymentApproval(p);
        address last = address(0);
        for (uint256 i; i < approvers.length; ++i) {
            address signer = approvers[i];
            if (signer <= last) revert ApproverOrderInvalid(signer);
            if (!registry.isWorkspaceApprover(p.workspaceId, signer)) revert NotWorkspaceApprover(signer);
            if (!SignatureChecker.isValidSignatureNow(signer, digest, sigs[i])) {
                revert InvalidApproverSignature(signer);
            }
            last = signer;
        }
        return uint8(approvers.length);
    }

    // ------------------------------------------------------------ consume / revoke

    /// @notice Step 2: uses up an authorization, once. SETTLER_ROLE only (the SpendVault).
    /// @dev Reverts if the terms differ from what was authorized, if it expired, or if the agent, provider,
    ///      policy, asset or hook stopped being valid since `authorize`.
    function consume(
        bytes32 paymentId,
        bytes32 agentId,
        address payTo,
        address asset,
        uint256 amountBaseUnits,
        address hook,
        bytes32 hookDataHash
    ) external onlyRole(SETTLER_ROLE) whenNotPaused {
        Authorization storage a = _authorizations[paymentId];
        if (a.status != AuthStatus.Authorized) revert NotAuthorized(paymentId);
        if (block.timestamp > a.expiresAt) revert AuthorizationExpired(paymentId);
        if (a.chainId != block.chainid) revert ChainMismatch();
        if (
            a.agentId != agentId || a.payTo != payTo || a.asset != asset || a.amountBaseUnits != amountBaseUnits
                || a.hook != hook || a.hookDataHash != hookDataHash
        ) revert BindingMismatch(paymentId);

        _checkLive(
            a.workspaceId,
            a.agentId,
            a.providerId,
            a.payTo,
            a.asset,
            a.hook,
            a.hookDataHash,
            a.policyHash,
            a.policyVersion,
            a.amountBaseUnits
        );

        a.status = AuthStatus.Consumed;
        a.consumedAt = uint64(block.timestamp);
        emit AuthorizationConsumed(paymentId, msg.sender, a.consumedAt);
    }

    /// @notice Cancels an unused authorization. AUTHORIZER_ROLE or PAUSER_ROLE.
    /// @dev Never paused-gated so the kill switch works during an incident (gap 8).
    function revoke(bytes32 paymentId) external {
        if (!hasRole(AUTHORIZER_ROLE, msg.sender) && !hasRole(PAUSER_ROLE, msg.sender)) revert NoRevokeRole();
        Authorization storage a = _authorizations[paymentId];
        if (a.status != AuthStatus.Authorized) revert NotAuthorized(paymentId);
        a.status = AuthStatus.Revoked;
        emit AuthorizationRevoked(paymentId, msg.sender);
    }

    // ------------------------------------------------------------ views

    /// @notice The stored record for a payment id. Status `None` means it was never authorized.
    function getAuthorization(bytes32 paymentId) external view returns (Authorization memory) {
        return _authorizations[paymentId];
    }

    /// @notice Pure read-only pre-check used by the controlled signer before submitting `consume`.
    function isReadyForSettlement(
        bytes32 paymentId,
        bytes32 agentId,
        address payTo,
        address asset,
        uint256 amountBaseUnits,
        address hook,
        bytes32 hookDataHash
    ) external view returns (bool) {
        Authorization storage a = _authorizations[paymentId];
        if (a.status != AuthStatus.Authorized || block.timestamp > a.expiresAt || a.chainId != block.chainid) {
            return false;
        }
        if (
            a.agentId != agentId || a.payTo != payTo || a.asset != asset || a.amountBaseUnits != amountBaseUnits
                || a.hook != hook || a.hookDataHash != hookDataHash
        ) {
            return false;
        }
        try this.checkLive(
            a.workspaceId,
            a.agentId,
            a.providerId,
            a.payTo,
            a.asset,
            a.hook,
            a.hookDataHash,
            a.policyHash,
            a.policyVersion,
            a.amountBaseUnits
        ) {
            return true;
        } catch {
            return false;
        }
    }

    // ------------------------------------------------------------ live Registry re-check

    /// @dev Re-reads the Registry at authorize and consume time. A pause, revoke, payTo change, policy bump
    ///      or allowlist removal between the two calls must stop settlement (spec §4.3).
    function _checkLive(
        bytes32 workspaceId,
        bytes32 agentId,
        bytes32 providerId,
        address payTo,
        address asset,
        address hook,
        bytes32 hookDataHash,
        bytes32 policyHash,
        uint64 policyVersion,
        uint256 amountBaseUnits
    ) internal view {
        IAegoraRegistry.AgentRecord memory agent = registry.getAgent(agentId);
        if (agent.status != IAegoraRegistry.EntityStatus.Active) revert AgentNotActive(agentId);
        if (agent.workspaceId != workspaceId) revert WorkspaceMismatch(agentId);

        IAegoraRegistry.ProviderRecord memory provider = registry.getProvider(workspaceId, providerId);
        if (provider.status != IAegoraRegistry.EntityStatus.Active) revert ProviderNotActive(providerId);
        if (provider.payTo != payTo) revert PayToMismatch(providerId);

        if (!registry.isAssetAllowed(asset)) revert AssetNotAllowed(asset);

        if (hook != address(0)) {
            if (!registry.isHookAllowed(hook)) revert HookNotAllowed(hook);
        } else if (hookDataHash != bytes32(0)) {
            revert HookDataHashMismatch();
        }

        IAegoraRegistry.PolicyAnchor memory policy = registry.getPolicy(agentId);
        if (!policy.exists || policy.revoked) revert PolicyNotLive(agentId);
        if (policy.expiresAt != 0 && block.timestamp > policy.expiresAt) revert PolicyNotLive(agentId);
        if (policy.policyHash != policyHash || policy.version != policyVersion) revert PolicyMismatch(agentId);
        if (policy.workspaceId != workspaceId) revert WorkspaceMismatch(agentId);

        IAegoraRegistry.AgentAssetLimit memory limit = registry.getAgentAssetLimit(agentId, asset);
        if (!limit.configured) revert LimitNotConfigured();
        if (amountBaseUnits > limit.hardLimitBaseUnits) {
            revert HardLimitExceeded(amountBaseUnits, limit.hardLimitBaseUnits);
        }
    }

    /// @notice External wrapper so `isReadyForSettlement` can use try/catch. It is a view and changes no state.
    function checkLive(
        bytes32 workspaceId,
        bytes32 agentId,
        bytes32 providerId,
        address payTo,
        address asset,
        address hook,
        bytes32 hookDataHash,
        bytes32 policyHash,
        uint64 policyVersion,
        uint256 amountBaseUnits
    ) external view {
        _checkLive(
            workspaceId,
            agentId,
            providerId,
            payTo,
            asset,
            hook,
            hookDataHash,
            policyHash,
            policyVersion,
            amountBaseUnits
        );
    }
}
