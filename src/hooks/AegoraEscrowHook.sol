// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IAegoraRegistry} from "../interfaces/IAegoraRegistry.sol";
import {IAegoraSettlementHook} from "../interfaces/IAegoraSettlementHook.sol";
import {IAegoraSpendVault} from "../interfaces/IAegoraSpendVault.sol";

/// @notice Deliverable escrow for agent jobs (spec §4.5). Instant settlement is used when no hook is set.
contract AegoraEscrowHook is AccessControl, Pausable, ReentrancyGuard, IAegoraSettlementHook {
    using SafeERC20 for IERC20;

    bytes32 public constant DISPUTE_RESOLVER_ROLE = keccak256("DISPUTE_RESOLVER_ROLE");
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");

    /// @dev Gap 7: a submitted escrow that nobody releases or disputes is refundable after this grace period.
    uint64 public constant SUBMITTED_GRACE_PERIOD = 7 days;

    /// @dev A disputed escrow that the resolver fails to resolve within this window can be refunded permissionlessly.
    uint64 public constant DISPUTE_TIMEOUT = 14 days;

    enum EscrowStatus {
        None,
        Funded,
        Submitted,
        Released,
        Disputed,
        Refunded
    }

    struct EscrowRecord {
        bytes32 workspaceId;
        bytes32 agentId;
        address payTo;
        address asset;
        uint256 amount;
        address evaluator;
        uint64 deadline;
        bytes32 termsHash;
        bytes32 deliverableHash;
        uint64 disputedAt;
        EscrowStatus status;
    }

    IAegoraRegistry public immutable registry;
    address public immutable vault;

    error ZeroAddress();
    error OnlyVault(address caller);
    error EscrowAlreadyExists(bytes32 paymentId);
    error ZeroEvaluator();
    error DeadlineNotInFuture(uint64 deadline);
    error Insolvent(address asset);
    error UnknownEscrow(bytes32 paymentId);
    error InvalidState(bytes32 paymentId, EscrowStatus current);
    error NotDeliverer(address caller);
    error NotReleaser(address caller);
    error NotDisputer(address caller);
    error DeadlinePassed(bytes32 paymentId);
    error DeadlineNotPassed(bytes32 paymentId);

    event EscrowFunded(
        bytes32 indexed paymentId,
        bytes32 indexed workspaceId,
        bytes32 indexed agentId,
        address payTo,
        address asset,
        uint256 amount,
        address evaluator,
        uint64 deadline,
        bytes32 termsHash
    );
    event DeliverableSubmitted(bytes32 indexed paymentId, bytes32 deliverableHash);
    event EscrowReleased(bytes32 indexed paymentId, address indexed payTo, uint256 amount, address by);
    event EscrowDisputed(bytes32 indexed paymentId, bytes32 reasonHash, address by);
    event DisputeResolved(bytes32 indexed paymentId, bool releasedToProvider);
    event EscrowRefunded(bytes32 indexed paymentId, bool expired);

    mapping(bytes32 paymentId => EscrowRecord) private _escrows;
    mapping(address asset => uint256) private _totalEscrowed;

    constructor(address admin, address registry_, address vault_) {
        if (admin == address(0) || registry_ == address(0) || vault_ == address(0)) revert ZeroAddress();
        registry = IAegoraRegistry(registry_);
        vault = vault_;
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

    // ------------------------------------------------------------ funding

    /// @notice Holds a payment in escrow. Only the SpendVault may call this.
    /// @dev `hookData` is (evaluator, deadline, termsHash).
    function onSettled(
        bytes32 paymentId,
        bytes32 workspaceId,
        bytes32 agentId,
        address payTo,
        address asset,
        uint256 amount,
        bytes calldata hookData
    ) external whenNotPaused nonReentrant {
        if (msg.sender != vault) revert OnlyVault(msg.sender);
        if (_escrows[paymentId].status != EscrowStatus.None) revert EscrowAlreadyExists(paymentId);

        (address evaluator, uint64 deadline, bytes32 termsHash) = abi.decode(hookData, (address, uint64, bytes32));
        if (evaluator == address(0)) revert ZeroEvaluator();
        if (deadline <= block.timestamp) revert DeadlineNotInFuture(deadline);

        // The vault has already transferred `amount` to this contract; solvency must cover all escrows.
        if (IERC20(asset).balanceOf(address(this)) < _totalEscrowed[asset] + amount) revert Insolvent(asset);
        _totalEscrowed[asset] += amount;

        _escrows[paymentId] = EscrowRecord({
            workspaceId: workspaceId,
            agentId: agentId,
            payTo: payTo,
            asset: asset,
            amount: amount,
            evaluator: evaluator,
            deadline: deadline,
            termsHash: termsHash,
            deliverableHash: bytes32(0),
            disputedAt: 0,
            status: EscrowStatus.Funded
        });
        emit EscrowFunded(paymentId, workspaceId, agentId, payTo, asset, amount, evaluator, deadline, termsHash);
    }

    // ------------------------------------------------------------ delivery and release

    /// @notice The provider records a hash of the delivered work before the deadline.
    function submitDeliverable(bytes32 paymentId, bytes32 deliverableHash) external {
        EscrowRecord storage r = _escrows[paymentId];
        if (r.status != EscrowStatus.Funded) revert InvalidState(paymentId, r.status);
        if (msg.sender != r.payTo) revert NotDeliverer(msg.sender);
        if (block.timestamp > r.deadline) revert DeadlinePassed(paymentId);
        r.deliverableHash = deliverableHash;
        r.status = EscrowStatus.Submitted;
        emit DeliverableSubmitted(paymentId, deliverableHash);
    }

    /// @notice Pays the provider. The evaluator or a workspace approver only.
    function release(bytes32 paymentId) external whenNotPaused nonReentrant {
        EscrowRecord storage r = _escrows[paymentId];
        if (r.status != EscrowStatus.Funded && r.status != EscrowStatus.Submitted) {
            revert InvalidState(paymentId, r.status);
        }
        if (msg.sender != r.evaluator && !registry.isWorkspaceApprover(r.workspaceId, msg.sender)) {
            revert NotReleaser(msg.sender);
        }
        _settleToProvider(r, EscrowStatus.Released);
        emit EscrowReleased(paymentId, r.payTo, r.amount, msg.sender);
    }

    // ------------------------------------------------------------ disputes and refunds

    /// @notice Freezes the escrow. The evaluator, a workspace approver or PAUSER_ROLE only.
    /// @dev The provider cannot open a dispute.
    function dispute(bytes32 paymentId, bytes32 reasonHash) external {
        EscrowRecord storage r = _escrows[paymentId];
        if (r.status != EscrowStatus.Funded && r.status != EscrowStatus.Submitted) {
            revert InvalidState(paymentId, r.status);
        }
        bool allowed = msg.sender == r.evaluator || hasRole(PAUSER_ROLE, msg.sender)
            || registry.isWorkspaceApprover(r.workspaceId, msg.sender);
        if (!allowed) revert NotDisputer(msg.sender);
        r.disputedAt = uint64(block.timestamp);
        r.status = EscrowStatus.Disputed;
        emit EscrowDisputed(paymentId, reasonHash, msg.sender);
    }

    /// @notice Decides a dispute: pay the provider or refund the agent. DISPUTE_RESOLVER_ROLE only.
    function resolveDispute(bytes32 paymentId, bool releaseToProvider)
        external
        onlyRole(DISPUTE_RESOLVER_ROLE)
        nonReentrant
    {
        EscrowRecord storage r = _escrows[paymentId];
        if (r.status != EscrowStatus.Disputed) revert InvalidState(paymentId, r.status);
        if (releaseToProvider) {
            _settleToProvider(r, EscrowStatus.Released);
        } else {
            _refundToVault(r, EscrowStatus.Refunded);
        }
        emit DisputeResolved(paymentId, releaseToProvider);
    }

    /// @notice Permissionless refund after expiry. Funded escrows expire at `deadline`; submitted escrows
    ///         expire after `deadline + SUBMITTED_GRACE_PERIOD` (gap 7); disputed escrows expire after
    ///         `disputedAt + DISPUTE_TIMEOUT` so funds can never be permanently locked if a resolver goes offline.
    function refundExpired(bytes32 paymentId) external nonReentrant {
        EscrowRecord storage r = _escrows[paymentId];
        if (r.status == EscrowStatus.None) revert UnknownEscrow(paymentId);
        if (r.status == EscrowStatus.Funded) {
            if (block.timestamp <= r.deadline) revert DeadlineNotPassed(paymentId);
        } else if (r.status == EscrowStatus.Submitted) {
            if (block.timestamp <= uint256(r.deadline) + SUBMITTED_GRACE_PERIOD) revert DeadlineNotPassed(paymentId);
        } else if (r.status == EscrowStatus.Disputed) {
            if (block.timestamp <= uint256(r.disputedAt) + DISPUTE_TIMEOUT) revert DeadlineNotPassed(paymentId);
        } else {
            revert InvalidState(paymentId, r.status);
        }
        _refundToVault(r, EscrowStatus.Refunded);
        emit EscrowRefunded(paymentId, true);
    }

    // ------------------------------------------------------------ internal

    function _settleToProvider(EscrowRecord storage r, EscrowStatus next) internal {
        uint256 amount = r.amount;
        address to = r.payTo;
        address asset = r.asset;
        r.status = next;
        _totalEscrowed[asset] -= amount;
        IERC20(asset).safeTransfer(to, amount);
    }

    function _refundToVault(EscrowRecord storage r, EscrowStatus next) internal {
        uint256 amount = r.amount;
        address asset = r.asset;
        bytes32 agentId = r.agentId;
        r.status = next;
        _totalEscrowed[asset] -= amount;
        // Gap 3: the vault pulls via transferFrom, so this contract must approve it first.
        IERC20(asset).forceApprove(vault, amount);
        IAegoraSpendVault(vault).refundFromHook(agentId, asset, amount);
    }

    // ------------------------------------------------------------ views

    /// @notice The escrow record for a payment.
    function getEscrow(bytes32 paymentId) external view returns (EscrowRecord memory) {
        return _escrows[paymentId];
    }

    /// @notice The amount of an asset currently locked in escrow.
    function totalEscrowed(address asset) external view returns (uint256) {
        return _totalEscrowed[asset];
    }
}
