// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC7579Hook} from "@openzeppelin/contracts/interfaces/draft-IERC7579.sol";
import {IAegoraRegistry} from "../interfaces/IAegoraRegistry.sol";
import {AegoraSpendVault} from "../AegoraSpendVault.sol";

/// @notice ERC-7579 hook module. Attaches Aegora guardrails to any compliant smart account without custody
///         migration (spec §4.7). Enforces single-call, default-exec-type executions only.
/// @dev Non-upgradeable. Per-account state lives in this module's storage, keyed by `msg.sender` (the account).
contract AegoraPolicyModule is IERC7579Hook {
    uint256 public constant MODULE_TYPE_HOOK = 4;
    bytes4 private constant EXECUTE_SELECTOR = bytes4(keccak256("execute(bytes32,bytes)"));

    struct AccountConfig {
        bool initialized;
        bytes32 agentId;
        address registry;
        address spendVault;
        bool enforceVaultOnly;
    }

    mapping(address account => AccountConfig) private _configs;
    mapping(address account => uint64) private _installEpoch;
    mapping(address account => mapping(uint64 epoch => mapping(address asset => uint256))) private _dailyLimits;
    mapping(address account => mapping(uint64 epoch => mapping(address asset => mapping(uint256 day => uint256))))
        private _dailySpent;

    error AlreadyInitialized(address account);
    error NotInitialized(address account);
    error InvalidConfig();
    error UnknownAgent(bytes32 agentId);
    error ModeNotSupported();
    error MalformedExecution();
    error NativeValueNotAllowed();
    error TargetNotAllowed(address target);
    error VaultOnlyEnforced();
    error AssetNotAllowed(address asset);
    error LimitNotConfigured();
    error AboveHardLimit(uint256 amount, uint256 hardLimit);
    error AboveAutonomousLimit(uint256 amount, uint256 autonomousLimit);
    error AccountDailyCapExceeded(uint256 requested, uint256 remaining);
    error BalanceDrainDetected(uint256 balanceBefore, uint256 balanceAfter, uint256 maxDelta);
    error AgentNotActive(bytes32 agentId);
    error PolicyNotActive(bytes32 agentId);
    error AgentMismatch();

    event ModuleInstalled(address indexed account, bytes32 indexed agentId, address spendVault);
    event ModuleUninstalled(address indexed account);
    event AccountDailyLimitSet(address indexed account, address indexed asset, uint256 limit);

    // ------------------------------------------------------------ ERC-7579 module surface

    /// @notice Attaches the guardrails to the calling smart account. `data` is (agentId, registry, spendVault,
    ///         enforceVaultOnly).
    function onInstall(bytes calldata data) external {
        AccountConfig storage cfg = _configs[msg.sender];
        if (cfg.initialized) revert AlreadyInitialized(msg.sender);
        (bytes32 agentId, address registry_, address spendVault_, bool enforceVaultOnly_) =
            abi.decode(data, (bytes32, address, address, bool));
        if (agentId == bytes32(0) || registry_ == address(0) || spendVault_ == address(0)) revert InvalidConfig();
        if (IAegoraRegistry(registry_).getAgent(agentId).status == IAegoraRegistry.EntityStatus.None) {
            revert UnknownAgent(agentId);
        }
        ++_installEpoch[msg.sender];
        _configs[msg.sender] = AccountConfig({
            initialized: true,
            agentId: agentId,
            registry: registry_,
            spendVault: spendVault_,
            enforceVaultOnly: enforceVaultOnly_
        });
        emit ModuleInstalled(msg.sender, agentId, spendVault_);
    }

    /// @notice Clears the account's module configuration on uninstall.
    /// @dev Daily limits and spend counters are keyed by an install epoch incremented on each `onInstall`, so a
    ///      reinstall starts with empty limit/spend state without deleting prior epoch storage.
    function onUninstall(bytes calldata) external {
        if (!_configs[msg.sender].initialized) revert NotInitialized(msg.sender);
        delete _configs[msg.sender];
        emit ModuleUninstalled(msg.sender);
    }

    /// @notice True for the ERC-7579 hook module type.
    function isModuleType(uint256 moduleTypeId) external pure returns (bool) {
        return moduleTypeId == MODULE_TYPE_HOOK;
    }

    /// @notice Whether the account has this module installed.
    function isInitialized(address account) external view returns (bool) {
        return _configs[account].initialized;
    }

    // ------------------------------------------------------------ account configuration

    /// @notice The account sets its own daily cap for an asset.
    /// @dev Called by the smart account itself (msg.sender is the account).
    function setDailyLimit(address asset, uint256 limit) external {
        if (!_configs[msg.sender].initialized) revert NotInitialized(msg.sender);
        _dailyLimits[msg.sender][_installEpoch[msg.sender]][asset] = limit;
        emit AccountDailyLimitSet(msg.sender, asset, limit);
    }

    // ------------------------------------------------------------ hooks

    /// @notice Runs before the account executes a call and reverts anything outside the policy.
    /// @dev Called by the account before executing `msgData`. The account's own validation decides who may
    ///      call it; this hook only limits what the call may do.
    function preCheck(address, uint256 msgValue, bytes calldata msgData) external returns (bytes memory hookData) {
        AccountConfig storage cfg = _configs[msg.sender];
        if (!cfg.initialized) revert NotInitialized(msg.sender);
        if (msgValue != 0) revert NativeValueNotAllowed();
        if (msgData.length < 4 || bytes4(msgData[:4]) != EXECUTE_SELECTOR) revert ModeNotSupported();

        (bytes32 mode, bytes memory exec) = abi.decode(msgData[4:], (bytes32, bytes));
        if (bytes1(mode) != 0x00 || bytes1(mode << 8) != 0x00) revert ModeNotSupported();

        (address target, uint256 value, bytes memory callData) = _decodeSingle(exec);
        if (value != 0) revert NativeValueNotAllowed();
        if (callData.length < 4) revert MalformedExecution();

        IAegoraRegistry registry = IAegoraRegistry(cfg.registry);
        IAegoraRegistry.AgentRecord memory agent = registry.getAgent(cfg.agentId);
        if (agent.status != IAegoraRegistry.EntityStatus.Active) revert AgentNotActive(cfg.agentId);
        if (!registry.isPolicyActive(cfg.agentId)) revert PolicyNotActive(cfg.agentId);

        bytes4 sel = bytes4(callData);
        bytes memory args = _tail(callData);

        if (sel == AegoraSpendVault.deposit.selector) {
            if (target != cfg.spendVault) revert TargetNotAllowed(target);
            (bytes32 depAgent, address asset, uint256 amount) = abi.decode(args, (bytes32, address, uint256));
            if (depAgent != cfg.agentId) revert AgentMismatch();
            if (!registry.isAssetAllowed(asset)) revert AssetNotAllowed(asset);
            AgentAssetLimitView memory lim = _limit(registry, cfg.agentId, asset);
            if (amount > lim.hard) revert AboveHardLimit(amount, lim.hard);
            _countDaily(msg.sender, asset, amount);
            return _snapshot(asset, amount);
        }

        if (sel == IERC20.approve.selector || sel == IERC20.transfer.selector) {
            (address to, uint256 amount) = abi.decode(args, (address, uint256));
            if (!registry.isAssetAllowed(target)) revert AssetNotAllowed(target);
            AgentAssetLimitView memory lim = _limit(registry, cfg.agentId, target);

            if (sel == IERC20.approve.selector && to == cfg.spendVault) {
                if (amount > lim.hard) revert AboveHardLimit(amount, lim.hard);
                return bytes("");
            }

            if (cfg.enforceVaultOnly) revert VaultOnlyEnforced();

            if (amount > lim.autonomous) revert AboveAutonomousLimit(amount, lim.autonomous);
            _countDaily(msg.sender, target, amount);
            return _snapshot(target, amount);
        }

        revert TargetNotAllowed(target);
    }

    /// @notice Runs after the call and reverts if the balance fell by more than was allowed.
    /// @dev Detects nested reentrant drains: the account's balance may fall by at most `maxDelta`.
    function postCheck(bytes calldata hookData) external view {
        if (hookData.length == 0) return;
        (bool check, address token, uint256 balanceBefore, uint256 maxDelta) =
            abi.decode(hookData, (bool, address, uint256, uint256));
        if (!check) return;
        uint256 balanceAfter = IERC20(token).balanceOf(msg.sender);
        if (balanceAfter < balanceBefore && balanceBefore - balanceAfter > maxDelta) {
            revert BalanceDrainDetected(balanceBefore, balanceAfter, maxDelta);
        }
    }

    // ------------------------------------------------------------ views

    /// @notice The account's module configuration.
    function configOf(address account) external view returns (AccountConfig memory) {
        return _configs[account];
    }

    /// @notice The account's daily cap for an asset.
    function dailyLimitOf(address account, address asset) external view returns (uint256) {
        return _dailyLimits[account][_installEpoch[account]][asset];
    }

    /// @notice How much of today's cap the account has used.
    function dailySpentOf(address account, address asset) external view returns (uint256) {
        return _dailySpent[account][_installEpoch[account]][asset][block.timestamp / 1 days];
    }

    // ------------------------------------------------------------ internal

    struct AgentAssetLimitView {
        uint256 hard;
        uint256 autonomous;
    }

    function _limit(IAegoraRegistry registry, bytes32 agentId, address asset)
        internal
        view
        returns (AgentAssetLimitView memory v)
    {
        IAegoraRegistry.AgentAssetLimit memory l = registry.getAgentAssetLimit(agentId, asset);
        if (!l.configured) revert LimitNotConfigured();
        v.hard = l.hardLimitBaseUnits;
        v.autonomous = l.autonomousLimitBaseUnits;
    }

    function _countDaily(address account, address asset, uint256 amount) internal {
        uint64 epoch = _installEpoch[account];
        uint256 day = block.timestamp / 1 days;
        uint256 used = _dailySpent[account][epoch][asset][day];
        uint256 limit = _dailyLimits[account][epoch][asset];
        uint256 remaining = limit > used ? limit - used : 0;
        if (amount > remaining) revert AccountDailyCapExceeded(amount, remaining);
        _dailySpent[account][epoch][asset][day] = used + amount;
    }

    function _snapshot(address token, uint256 maxDelta) internal view returns (bytes memory) {
        return abi.encode(true, token, IERC20(token).balanceOf(msg.sender), maxDelta);
    }

    function _decodeSingle(bytes memory exec)
        internal
        pure
        returns (address target, uint256 value, bytes memory callData)
    {
        if (exec.length < 52) revert MalformedExecution();
        assembly {
            target := shr(96, mload(add(exec, 32)))
            value := mload(add(exec, 52))
        }
        callData = new bytes(exec.length - 52);
        for (uint256 i; i < callData.length; ++i) {
            callData[i] = exec[52 + i];
        }
    }

    function _tail(bytes memory data) internal pure returns (bytes memory out) {
        out = new bytes(data.length - 4);
        for (uint256 i; i < out.length; ++i) {
            out[i] = data[4 + i];
        }
    }
}
