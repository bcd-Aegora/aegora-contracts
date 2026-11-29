// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

interface IAegoraPaymentManagerVault {
    function settlementAsset() external view returns (address);

    function consume(
        bytes32 paymentId,
        bytes32 agentId,
        address payTo,
        address asset,
        uint256 amountBaseUnits
    ) external;
}

interface IAegoraRegistryVault {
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

    function getAgent(bytes32 agentId) external view returns (AgentRecord memory);
}

contract AegoraSpendVault is AccessControl, Pausable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    bytes32 public constant EXECUTOR_ROLE = keccak256("EXECUTOR_ROLE");
    bytes32 public constant FUND_MANAGER_ROLE = keccak256("FUND_MANAGER_ROLE");
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");

    IAegoraPaymentManagerVault public immutable paymentManager;
    IAegoraRegistryVault public immutable registry;
    IERC20 public immutable settlementAsset;

    mapping(bytes32 agentId => uint256 balance) private _balances;
    mapping(bytes32 agentId => uint256 limit) private _dailyLimits;
    mapping(bytes32 agentId => mapping(uint256 day => uint256 spent)) private _spent;
    mapping(bytes32 agentId => bool revoked) private _revokedAgents;

    error ZeroAdmin();
    error ZeroPaymentManager();
    error ZeroRegistry();
    error ZeroAgent();
    error ZeroAmount();
    error AgentDoesNotExist();
    error InsufficientBalance();
    error DailyLimitExceeded();
    error ZeroRecipient();
    error AgentAlreadyRevoked();
    error AgentRevokedInVault();

    event Deposited(bytes32 indexed agentId, address indexed depositor, uint256 amount);
    event DailyLimitSet(bytes32 indexed agentId, uint256 limit);
    event PaymentExecuted(
        bytes32 indexed paymentId,
        bytes32 indexed agentId,
        address indexed payTo,
        uint256 amount,
        uint256 day
    );
    event Withdrawn(bytes32 indexed agentId, address indexed to, uint256 amount);
    event AgentRevoked(bytes32 indexed agentId);

    constructor(address admin, address paymentManagerAddress, address registryAddress) {
        if (admin == address(0)) revert ZeroAdmin();
        if (paymentManagerAddress == address(0)) revert ZeroPaymentManager();
        if (registryAddress == address(0)) revert ZeroRegistry();

        paymentManager = IAegoraPaymentManagerVault(paymentManagerAddress);
        registry = IAegoraRegistryVault(registryAddress);

        address asset = paymentManager.settlementAsset();
        settlementAsset = IERC20(asset);

        _grantRole(DEFAULT_ADMIN_ROLE, admin);
    }

    function deposit(bytes32 agentId, uint256 amount)
        external
        whenNotPaused
        nonReentrant
    {
        if (agentId == bytes32(0)) revert ZeroAgent();
        if (amount == 0) revert ZeroAmount();

        IAegoraRegistryVault.AgentRecord memory agent = registry.getAgent(agentId);
        if (agent.status == IAegoraRegistryVault.EntityStatus.None) revert AgentDoesNotExist();
        if (_revokedAgents[agentId]) revert AgentRevokedInVault();

        uint256 balanceBefore = settlementAsset.balanceOf(address(this));
        settlementAsset.safeTransferFrom(msg.sender, address(this), amount);
        uint256 received = settlementAsset.balanceOf(address(this)) - balanceBefore;

        _balances[agentId] += received;
        emit Deposited(agentId, msg.sender, received);
    }

    function setDailyLimit(bytes32 agentId, uint256 limit)
        external
        onlyRole(FUND_MANAGER_ROLE)
    {
        if (agentId == bytes32(0)) revert ZeroAgent();
        IAegoraRegistryVault.AgentRecord memory agent = registry.getAgent(agentId);
        if (agent.status == IAegoraRegistryVault.EntityStatus.None) revert AgentDoesNotExist();
        _dailyLimits[agentId] = limit;
        emit DailyLimitSet(agentId, limit);
    }

    function executePayment(
        bytes32 paymentId,
        bytes32 agentId,
        address payTo,
        uint256 amount
    ) external onlyRole(EXECUTOR_ROLE) whenNotPaused nonReentrant {
        if (_revokedAgents[agentId]) revert AgentRevokedInVault();
        if (amount == 0) revert ZeroAmount();
        if (_balances[agentId] < amount) revert InsufficientBalance();

        uint256 day = block.timestamp / 1 days;
        if (_spent[agentId][day] + amount > _dailyLimits[agentId]) revert DailyLimitExceeded();

        _balances[agentId] -= amount;
        _spent[agentId][day] += amount;

        paymentManager.consume(paymentId, agentId, payTo, address(settlementAsset), amount);

        settlementAsset.safeTransfer(payTo, amount);
        emit PaymentExecuted(paymentId, agentId, payTo, amount, day);
    }

    function withdraw(bytes32 agentId, address to, uint256 amount)
        external
        onlyRole(FUND_MANAGER_ROLE)
        nonReentrant
    {
        if (to == address(0)) revert ZeroRecipient();
        if (amount == 0) revert ZeroAmount();
        if (amount > _balances[agentId]) revert InsufficientBalance();

        _balances[agentId] -= amount;
        settlementAsset.safeTransfer(to, amount);
        emit Withdrawn(agentId, to, amount);
    }

    function balanceOf(bytes32 agentId) external view returns (uint256) {
        return _balances[agentId];
    }

    function dailyLimitOf(bytes32 agentId) external view returns (uint256) {
        return _dailyLimits[agentId];
    }

    function spentToday(bytes32 agentId) external view returns (uint256) {
        return _spent[agentId][block.timestamp / 1 days];
    }

    function revokeAgent(bytes32 agentId) external onlyRole(PAUSER_ROLE) {
        if (agentId == bytes32(0)) revert ZeroAgent();
        IAegoraRegistryVault.AgentRecord memory agent = registry.getAgent(agentId);
        if (agent.status == IAegoraRegistryVault.EntityStatus.None) revert AgentDoesNotExist();
        if (_revokedAgents[agentId]) revert AgentAlreadyRevoked();

        // This local switch remains effective if Registry action is delayed or unavailable.
        _revokedAgents[agentId] = true;
        emit AgentRevoked(agentId);
    }

    function isAgentRevoked(bytes32 agentId) external view returns (bool) {
        return _revokedAgents[agentId];
    }

    function pause() external onlyRole(PAUSER_ROLE) {
        _pause();
    }

    function unpause() external onlyRole(PAUSER_ROLE) {
        _unpause();
    }
}
