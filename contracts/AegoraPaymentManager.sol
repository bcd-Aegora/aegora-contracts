// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

/**
 * @title AegoraPaymentManager
 * @notice Records bound payment authorizations and prevents replay (ADR-0010).
 * @dev The controlled payment signer (SETTLER_ROLE) may mark an authorization consumed
 *      only when amount, payTo, asset, and agent match exactly. This contract does not
 *      hold funds or perform ERC-20 transfers.
 */
contract AegoraPaymentManager is AccessControl, Pausable {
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
        address payTo;
        address asset;
        uint256 amountBaseUnits;
        bytes32 policyHash;
        uint64 policyVersion;
        bytes32 approvalRef;
        uint64 expiresAt;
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
        uint64 expiresAt
    );
    event AuthorizationConsumed(bytes32 indexed paymentId, address indexed settler, uint64 consumedAt);
    event AuthorizationRevoked(bytes32 indexed paymentId);

    constructor(address admin) {
        require(admin != address(0), "PaymentManager: zero admin");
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

        _authorizations[paymentId] = Authorization({
            status: AuthStatus.Authorized,
            agentId: agentId,
            payTo: payTo,
            asset: asset,
            amountBaseUnits: amountBaseUnits,
            policyHash: policyHash,
            policyVersion: policyVersion,
            approvalRef: approvalRef,
            expiresAt: expiresAt,
            consumedAt: 0
        });

        emit AuthorizationRecorded(
            paymentId,
            agentId,
            payTo,
            asset,
            amountBaseUnits,
            policyHash,
            policyVersion,
            approvalRef,
            expiresAt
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
        require(auth.agentId == agentId, "PaymentManager: agent mismatch");
        require(auth.payTo == payTo, "PaymentManager: payTo mismatch");
        require(auth.asset == asset, "PaymentManager: asset mismatch");
        require(auth.amountBaseUnits == amountBaseUnits, "PaymentManager: amount mismatch");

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
        return
            auth.status == AuthStatus.Authorized &&
            block.timestamp <= auth.expiresAt &&
            auth.agentId == agentId &&
            auth.payTo == payTo &&
            auth.asset == asset &&
            auth.amountBaseUnits == amountBaseUnits;
    }
}
