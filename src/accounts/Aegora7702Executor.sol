// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IAegoraRegistry} from "../interfaces/IAegoraRegistry.sol";

/// @notice Code installed on a delegating EOA via EIP-7702. Owner self-calls administer session keys.
///         Session keys may make a configured ERC-20 transfer/approval or native value-only call, subject to
///         value, recipient and cumulative token caps, and only while the Registry agent and policy are active.
/// @dev Non-upgradeable. No constructor state and no immutables: the code is copied to the EOA.
contract Aegora7702Executor {
    /// @dev ERC-7201 namespace. `forge test` verifies the slot against the formula (Task 11, Step 2).
    /// @custom:storage-location erc7201:aegora.storage.7702Executor.v1
    struct Storage {
        uint64 sessionEpoch;
        mapping(address key => SessionKey) sessionKeys;
    }

    struct SessionKeyConfig {
        bytes32 agentId;
        address registry;
        address target;
        bytes4 selector;
        address allowedRecipient;
        uint256 maxNativeValuePerCall;
        /// @notice Total native value this session key may send across all calls until reconfigured or epoch incremented.
        uint256 maxCumulativeNativeValue;
        uint256 maxTokenAmountPerCall;
        uint256 maxCumulativeTokenAmount;
        uint64 validAfter;
        uint64 validUntil;
    }

    struct SessionKey {
        bool active;
        uint64 epoch;
        bytes32 agentId;
        address registry;
        address target;
        bytes4 selector;
        address allowedRecipient;
        uint256 maxNativeValuePerCall;
        /// @notice Total native value this session key may send across all calls until reconfigured or epoch incremented.
        uint256 maxCumulativeNativeValue;
        uint256 maxTokenAmountPerCall;
        uint256 maxCumulativeTokenAmount;
        uint256 cumulativeTokenSpent;
        uint256 cumulativeNativeSpent;
        uint64 validAfter;
        uint64 validUntil;
    }

    struct Call {
        address target;
        uint256 value;
        bytes data;
    }

    /// @dev keccak256(abi.encode(uint256(keccak256("aegora.storage.7702Executor.v1")) - 1)) & ~bytes32(uint256(0xff))
    /// If solc rejects the formula as a constant initializer, hardcode its value (compute it once with
    /// `cast keccak`). `test_storageSlotMatchesErc7201Formula` recomputes the formula, so a drifted literal fails the test.
    bytes32 private constant _STORAGE_LOCATION =
        keccak256(abi.encode(uint256(keccak256("aegora.storage.7702Executor.v1")) - 1)) & ~bytes32(uint256(0xff));

    error NotSelf();
    error InvalidKey();
    error ZeroAddress();
    error InvalidWindow();
    error SessionInactive(address key);
    error SessionOutsideWindow(address key);
    error TargetNotAllowed(address target);
    error SelectorNotAllowed(bytes4 selector);
    error NativeValueExceeded(uint256 value);
    error InvalidNativeCap();
    error CumulativeNativeExceeded(uint256 next);
    error AgentNotActive(bytes32 agentId);
    error PolicyNotActive(bytes32 agentId);
    error MalformedTokenCall();
    error RecipientNotAllowed(address to);
    error TokenAmountExceeded(uint256 amount);
    error CumulativeCapExceeded(uint256 next);
    error CallFailed(bytes returndata);

    event SessionKeySet(address indexed key, bytes32 indexed agentId, address target, bytes4 selector);
    event SessionKeyRevoked(address indexed key);
    event SessionEpochIncremented(uint64 newEpoch);

    modifier onlySelf() {
        if (msg.sender != address(this)) revert NotSelf();
        _;
    }

    receive() external payable {}

    function _s() private pure returns (Storage storage s) {
        bytes32 slot = _STORAGE_LOCATION;
        assembly {
            s.slot := slot
        }
    }

    // ------------------------------------------------------------ owner administration

    /// @notice Gives a key permission for one kind of call, with limits and a time window. Account owner only.
    function setSessionKey(address key, SessionKeyConfig calldata c) external onlySelf {
        if (key == address(0) || key == address(this)) revert InvalidKey();
        if (c.registry == address(0)) revert ZeroAddress();
        if (c.target == address(0)) revert ZeroAddress();
        if (c.target == address(this)) revert InvalidKey();
        bool tokenSelector = c.selector == IERC20.transfer.selector || c.selector == IERC20.approve.selector;
        bool nativeTransfer = c.selector == bytes4(0);
        if (!tokenSelector && !nativeTransfer) revert SelectorNotAllowed(c.selector);
        if (tokenSelector && c.allowedRecipient == address(0)) revert ZeroAddress();
        if (c.validAfter >= c.validUntil || c.validUntil <= block.timestamp) revert InvalidWindow();
        if (c.maxCumulativeNativeValue < c.maxNativeValuePerCall) revert InvalidNativeCap();
        Storage storage s = _s();
        s.sessionKeys[key] = SessionKey({
            active: true,
            epoch: s.sessionEpoch,
            agentId: c.agentId,
            registry: c.registry,
            target: c.target,
            selector: c.selector,
            allowedRecipient: c.allowedRecipient,
            maxNativeValuePerCall: c.maxNativeValuePerCall,
            maxCumulativeNativeValue: c.maxCumulativeNativeValue,
            maxTokenAmountPerCall: c.maxTokenAmountPerCall,
            maxCumulativeTokenAmount: c.maxCumulativeTokenAmount,
            cumulativeTokenSpent: 0,
            cumulativeNativeSpent: 0,
            validAfter: c.validAfter,
            validUntil: c.validUntil
        });
        emit SessionKeySet(key, c.agentId, c.target, c.selector);
    }

    /// @notice Disables one session key. Account owner only.
    function revokeSessionKey(address key) external onlySelf {
        _s().sessionKeys[key].active = false;
        emit SessionKeyRevoked(key);
    }

    /// @notice Disables every session key at once. Account owner only.
    function incrementSessionEpoch() external onlySelf {
        Storage storage s = _s();
        s.sessionEpoch += 1;
        emit SessionEpochIncremented(s.sessionEpoch);
    }

    // ------------------------------------------------------------ execution

    /// @notice Owner self-call or active session key. Session keys are limited to the single configured call.
    function execute(address target, uint256 value, bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(this)) {
            _validateSessionCall(msg.sender, target, value, data);
        }
        return _call(target, value, data);
    }

    /// @notice Owner-only batch (gap 2). Session keys cannot batch.
    function executeBatch(Call[] calldata calls) external onlySelf returns (bytes[] memory results) {
        results = new bytes[](calls.length);
        for (uint256 i; i < calls.length; ++i) {
            results[i] = _call(calls[i].target, calls[i].value, calls[i].data);
        }
    }

    /// @notice A session key's limits and how much it has used.
    function getSessionKey(address key) external view returns (SessionKey memory) {
        return _s().sessionKeys[key];
    }

    /// @notice Keys created in an earlier epoch are dead.
    function sessionEpoch() external view returns (uint64) {
        return _s().sessionEpoch;
    }

    // ------------------------------------------------------------ internal

    /// @dev Enforces the window, target, function, recipient, caps and live agent and policy status.
    function _validateSessionCall(address key, address target, uint256 value, bytes calldata data) internal {
        Storage storage s = _s();
        SessionKey storage k = s.sessionKeys[key];
        if (!k.active || k.epoch != s.sessionEpoch) revert SessionInactive(key);
        if (block.timestamp < k.validAfter || block.timestamp > k.validUntil) revert SessionOutsideWindow(key);
        if (target != k.target) revert TargetNotAllowed(target);
        bytes4 sel;
        if (data.length == 0) {
            sel = bytes4(0);
        } else {
            if (data.length < 4) revert SelectorNotAllowed(bytes4(0));
            sel = bytes4(data[:4]);
        }
        if (sel != k.selector) revert SelectorNotAllowed(sel);
        bool tokenSelector = sel == IERC20.transfer.selector || sel == IERC20.approve.selector;
        if (!tokenSelector && sel != bytes4(0)) revert SelectorNotAllowed(sel);
        if (sel == bytes4(0) && data.length != 0) revert SelectorNotAllowed(sel);
        if (value > k.maxNativeValuePerCall) revert NativeValueExceeded(value);
        uint256 nextNative = k.cumulativeNativeSpent + value;
        if (nextNative > k.maxCumulativeNativeValue) revert CumulativeNativeExceeded(nextNative);
        k.cumulativeNativeSpent = nextNative;

        IAegoraRegistry.AgentRecord memory a = IAegoraRegistry(k.registry).getAgent(k.agentId);
        if (a.status != IAegoraRegistry.EntityStatus.Active) revert AgentNotActive(k.agentId);
        if (!IAegoraRegistry(k.registry).isPolicyActive(k.agentId)) revert PolicyNotActive(k.agentId);

        if (tokenSelector) {
            if (data.length < 68) revert MalformedTokenCall();
            (address to, uint256 amount) = abi.decode(data[4:], (address, uint256));
            if (to != k.allowedRecipient) revert RecipientNotAllowed(to);
            if (amount > k.maxTokenAmountPerCall) revert TokenAmountExceeded(amount);
            uint256 next = k.cumulativeTokenSpent + amount;
            if (next > k.maxCumulativeTokenAmount) revert CumulativeCapExceeded(next);
            k.cumulativeTokenSpent = next;
        }
    }

    function _call(address target, uint256 value, bytes memory data) internal returns (bytes memory) {
        // slither-disable-next-line arbitrary-send-eth,calls-loop,low-level-calls: Session keys are gated by _validateSessionCall (single target/selector/value cap); owner may self-call arbitrary targets by design. test_sessionKeyCanCallAllowedTarget, test_wrongTargetReverts in Aegora7702Executor.t.sol
        (bool ok, bytes memory ret) = target.call{value: value}(data);
        if (!ok) revert CallFailed(ret);
        return ret;
    }
}
