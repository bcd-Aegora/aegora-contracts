// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IAegoraRegistry} from "./interfaces/IAegoraRegistry.sol";
import {IAegoraPaymentManager} from "./interfaces/IAegoraPaymentManager.sol";
import {IAegoraSettlementHook} from "./interfaces/IAegoraSettlementHook.sol";

/// @notice Multi-asset, per-agent fund custody with daily caps and a local kill switch (spec §4.4).
/// @dev Only EXECUTOR_ROLE may spend, and only after PaymentManager.consume succeeds.
contract AegoraSpendVault is AccessControl, Pausable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    bytes32 public constant EXECUTOR_ROLE = keccak256("EXECUTOR_ROLE");
    bytes32 public constant FUND_MANAGER_ROLE = keccak256("FUND_MANAGER_ROLE");
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");

    IAegoraRegistry public immutable registry;
    IAegoraPaymentManager public immutable paymentManager;

    error ZeroAddress();
    error ZeroAmount();
    error AssetNotAllowed(address asset);
    error UnknownAgent(bytes32 agentId);
    error AgentRevokedInRegistry(bytes32 agentId);
    error AgentRevokedLocally(bytes32 agentId);
    error AlreadyRevokedLocally(bytes32 agentId);
    error InsufficientBalance(bytes32 agentId, address asset, uint256 requested, uint256 available);
    error DailyLimitExceeded(bytes32 agentId, address asset, uint256 requested, uint256 remaining);
    error AssetDepositCapExceeded(address asset, uint256 resultingBalance, uint256 cap);
    error UnexpectedHookData();
    error HookNotAllowed(address hook);
    error ZeroReceived();
    error CallerNotHook(address caller);

    event Deposited(bytes32 indexed agentId, address indexed asset, address indexed from, uint256 received);
    event Withdrawn(bytes32 indexed agentId, address indexed asset, address indexed to, uint256 amount);
    event DailyLimitSet(bytes32 indexed agentId, address indexed asset, uint256 limit);
    event AssetDepositCapSet(address indexed asset, uint256 cap);
    event AgentRevokedLocallyEvent(bytes32 indexed agentId);
    event PaymentExecuted(
        bytes32 indexed paymentId,
        bytes32 indexed agentId,
        address indexed asset,
        address payTo,
        uint256 amount,
        address hook,
        uint256 hookReceived
    );
    event RefundCredited(bytes32 indexed agentId, address indexed asset, address indexed hook, uint256 received);

    mapping(bytes32 agentId => mapping(address asset => uint256)) private _balances;
    mapping(bytes32 agentId => mapping(address asset => uint256)) private _dailyLimits;
    mapping(bytes32 agentId => mapping(address asset => mapping(uint256 day => uint256))) private _spent;
    mapping(bytes32 agentId => bool) private _revokedAgents;
    mapping(address hook => bool) private _hookSettled;
    mapping(address asset => uint256) private _assetDepositCaps;
    mapping(address asset => uint256) private _totalAccounted;

    constructor(address admin, address registry_, address paymentManager_) {
        if (admin == address(0) || registry_ == address(0) || paymentManager_ == address(0)) revert ZeroAddress();
        registry = IAegoraRegistry(registry_);
        paymentManager = IAegoraPaymentManager(paymentManager_);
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

    /// @notice Adds funds to an agent's balance. Anyone may fund a registered agent that is not revoked.
    /// @dev Credits the amount actually received, so fee-on-transfer tokens cannot inflate a balance.
    function deposit(bytes32 agentId, address asset, uint256 amount) external whenNotPaused nonReentrant {
        if (amount == 0) revert ZeroAmount();
        if (!registry.isAssetAllowed(asset)) revert AssetNotAllowed(asset);
        _requireUsableAgent(agentId);

        uint256 before = IERC20(asset).balanceOf(address(this));
        IERC20(asset).safeTransferFrom(msg.sender, address(this), amount);
        uint256 afterBal = IERC20(asset).balanceOf(address(this));
        uint256 received = afterBal - before;
        // slither-disable-next-line incorrect-equality: Fail closed on zero-received deposits, matching refundFromHook.
        if (received == 0) revert ZeroReceived();

        uint256 nextAccounted = _totalAccounted[asset] + received;
        uint256 cap = _assetDepositCaps[asset];
        if (cap != 0 && nextAccounted > cap) revert AssetDepositCapExceeded(asset, nextAccounted, cap);

        _totalAccounted[asset] = nextAccounted;
        _balances[agentId][asset] += received;
        emit Deposited(agentId, asset, msg.sender, received);
    }

    /// @notice Sets a global TVL deposit cap for `asset`. `0` disables the cap.
    function setAssetDepositCap(address asset, uint256 cap) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (asset == address(0)) revert ZeroAddress();
        _assetDepositCaps[asset] = cap;
        emit AssetDepositCapSet(asset, cap);
    }

    /// @notice Caps what an agent can spend per UTC day in one asset. FUND_MANAGER_ROLE only.
    /// @dev The default is zero, so an agent cannot spend until a limit is set.
    function setDailyLimit(bytes32 agentId, address asset, uint256 limit) external onlyRole(FUND_MANAGER_ROLE) {
        if (!registry.isAssetAllowed(asset)) revert AssetNotAllowed(asset);
        _requireUsableAgent(agentId);
        _dailyLimits[agentId][asset] = limit;
        emit DailyLimitSet(agentId, asset, limit);
    }

    // ------------------------------------------------------------ treasury

    /// @notice Returns an agent's unspent balance to `to`. FUND_MANAGER_ROLE only.
    /// @dev Works while paused and for revoked agents so the treasury can always recover funds (spec §4.4).
    function withdraw(bytes32 agentId, address asset, address to, uint256 amount)
        external
        onlyRole(FUND_MANAGER_ROLE)
        nonReentrant
    {
        if (to == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        uint256 available = _balances[agentId][asset];
        if (available < amount) revert InsufficientBalance(agentId, asset, amount, available);
        _balances[agentId][asset] = available - amount;
        _totalAccounted[asset] -= amount;
        IERC20(asset).safeTransfer(to, amount);
        emit Withdrawn(agentId, asset, to, amount);
    }

    /// @notice Permanently stops an agent spending from this vault. PAUSER_ROLE only.
    /// @dev Never paused-gated (gap 8). Permanent local kill switch, effective even if Registry sync lags.
    function revokeAgent(bytes32 agentId) external onlyRole(PAUSER_ROLE) {
        if (_revokedAgents[agentId]) revert AlreadyRevokedLocally(agentId);
        _revokedAgents[agentId] = true;
        emit AgentRevokedLocallyEvent(agentId);
    }

    // ------------------------------------------------------------ execution

    /// @notice Pays out of an agent's balance for an authorized payment. EXECUTOR_ROLE only.
    /// @dev Needs enough balance, room under the daily limit and a successful `consume`. With a hook, the
    ///      money goes to the hook (for example escrow) instead of straight to `payTo_`.
    /// @dev Effects before interactions. PaymentManager.consume is the authorization gate: if it reverts, the
    ///      whole call reverts and no balance or counter changes persist.
    // slither-disable-next-line reentrancy-benign: `_hookSettled` is written after `consume` and `onSettled`. Safe because executePayment is nonReentrant, both callees are trusted (PaymentManager, allowlisted hook), and any revert rolls the flag back. test_refundFromDelistedSettledHookSucceeds in AegoraSpendVaultExecution.t.sol
    // slither-disable-next-line reentrancy-benign: `_hookSettled` is written after `consume` and `onSettled`. Safe because executePayment is nonReentrant, both callees are trusted (PaymentManager, allowlisted hook), and any revert rolls the flag back. test_refundFromDelistedSettledHookSucceeds in AegoraSpendVaultExecution.t.sol
    function executePayment(
        bytes32 paymentId,
        bytes32 agentId,
        address asset,
        address payTo_,
        uint256 amount,
        address hook,
        bytes calldata hookData
    ) external onlyRole(EXECUTOR_ROLE) whenNotPaused nonReentrant {
        if (_revokedAgents[agentId]) revert AgentRevokedLocally(agentId);
        if (amount == 0) revert ZeroAmount();
        if (hook == address(0) && hookData.length != 0) revert UnexpectedHookData();

        uint256 available = _balances[agentId][asset];
        if (available < amount) revert InsufficientBalance(agentId, asset, amount, available);
        _spendDaily(agentId, asset, amount);

        _balances[agentId][asset] = available - amount;
        _totalAccounted[asset] -= amount;

        bytes32 hookDataHash = hook == address(0) ? bytes32(0) : keccak256(hookData);
        paymentManager.consume(paymentId, agentId, payTo_, asset, amount, hook, hookDataHash);

        uint256 hookReceived = 0;
        if (hook == address(0)) {
            IERC20(asset).safeTransfer(payTo_, amount);
        } else {
            if (!registry.isHookAllowed(hook)) revert HookNotAllowed(hook);
            bytes32 workspaceId = registry.getAgent(agentId).workspaceId;
            uint256 hookBefore = IERC20(asset).balanceOf(hook);
            IERC20(asset).safeTransfer(hook, amount);
            hookReceived = IERC20(asset).balanceOf(hook) - hookBefore;
            // slither-disable-next-line incorrect-equality: Fail closed on fee-on-transfer assets; hook must receive a positive balance delta. test_feeOnTransferHookCountsReceivedAmount in AegoraSpendVaultExecution.t.sol
            if (hookReceived == 0) revert ZeroReceived();
            IAegoraSettlementHook(hook)
                .onSettled(paymentId, workspaceId, agentId, payTo_, asset, hookReceived, hookData);
            _hookSettled[hook] = true;
        }

        emit PaymentExecuted(paymentId, agentId, asset, payTo_, amount, hook, hookReceived);
    }

    /// @notice Hooks return funds here (escrow refunds). Allowlisted hooks, or hooks that have settled through this
    ///         vault, may refund. Asset allowlisting is not checked on refunds (same as `withdraw`). Deliberately does
    ///         not reset daily spend.
    /// @dev Not paused-gated: refunds must flow during an incident (gap 8).
    function refundFromHook(bytes32 agentId, address asset, uint256 amount) external nonReentrant {
        if (!registry.isHookAllowed(msg.sender) && !_hookSettled[msg.sender]) revert CallerNotHook(msg.sender);
        if (amount == 0) revert ZeroAmount();
        IAegoraRegistry.AgentRecord memory a = registry.getAgent(agentId);
        if (a.status == IAegoraRegistry.EntityStatus.None) revert UnknownAgent(agentId);

        uint256 before = IERC20(asset).balanceOf(address(this));
        IERC20(asset).safeTransferFrom(msg.sender, address(this), amount);
        uint256 received = IERC20(asset).balanceOf(address(this)) - before;
        // slither-disable-next-line incorrect-equality: Fail closed on fee-on-transfer refunds; vault credits only measured inbound amount. test_refundFromHookCreditsWithoutResettingSpent in AegoraSpendVaultExecution.t.sol
        if (received == 0) revert ZeroReceived();

        _totalAccounted[asset] += received;
        _balances[agentId][asset] += received;
        emit RefundCredited(agentId, asset, msg.sender, received);
    }

    // ------------------------------------------------------------ internal

    function _requireUsableAgent(bytes32 agentId) internal view {
        if (_revokedAgents[agentId]) revert AgentRevokedLocally(agentId);
        IAegoraRegistry.AgentRecord memory a = registry.getAgent(agentId);
        if (a.status == IAegoraRegistry.EntityStatus.None) revert UnknownAgent(agentId);
        if (a.status == IAegoraRegistry.EntityStatus.Revoked) revert AgentRevokedInRegistry(agentId);
    }

    /// @dev Counts `amount` against today's cap. Refunds never decrement this counter (spec §4.4 invariant).
    function _spendDaily(bytes32 agentId, address asset, uint256 amount) internal {
        uint256 day = block.timestamp / 1 days;
        uint256 used = _spent[agentId][asset][day];
        uint256 limit = _dailyLimits[agentId][asset];
        uint256 remaining = limit > used ? limit - used : 0;
        if (amount > remaining) revert DailyLimitExceeded(agentId, asset, amount, remaining);
        _spent[agentId][asset][day] = used + amount;
    }

    // ------------------------------------------------------------ views

    /// @notice Unspent funds held for an agent, in the asset's base units.
    function balanceOf(bytes32 agentId, address asset) external view returns (uint256) {
        return _balances[agentId][asset];
    }

    /// @notice The agent's daily cap for an asset.
    function dailyLimitOf(bytes32 agentId, address asset) external view returns (uint256) {
        return _dailyLimits[agentId][asset];
    }

    /// @notice How much of today's (UTC) cap has been used.
    function spentToday(bytes32 agentId, address asset) external view returns (uint256) {
        return _spent[agentId][asset][block.timestamp / 1 days];
    }

    /// @notice Whether the vault's own kill switch is set for this agent.
    function isAgentRevokedLocally(bytes32 agentId) external view returns (bool) {
        return _revokedAgents[agentId];
    }

    /// @notice Whether a hook has ever settled here, which lets it keep refunding.
    function hasSettledViaHook(address hook) external view returns (bool) {
        return _hookSettled[hook];
    }

    /// @notice The vault-wide deposit cap for an asset. Zero means no cap.
    function assetDepositCapOf(address asset) external view returns (uint256) {
        return _assetDepositCaps[asset];
    }

    /// @notice The sum of all agent balances the vault holds for an asset.
    function totalAccountedOf(address asset) external view returns (uint256) {
        return _totalAccounted[asset];
    }
}
