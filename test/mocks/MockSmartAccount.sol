// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IAegoraPolicyModuleHook} from "./IAegoraPolicyModuleHook.sol";

/// @dev Minimal ERC-7579-style account. Runs installed hooks around a single-call execution.
///      Only supports single-call mode (0x00) with default exec type (0x00), matching the module's rules.
contract MockSmartAccount {
    address public hook;
    address public owner;

    error HookNotInstalled();

    constructor(address owner_) {
        owner = owner_;
    }

    function installHook(address module, bytes calldata data) external {
        require(msg.sender == owner, "not owner");
        hook = module;
        IAegoraPolicyModuleHook(module).onInstall(data);
    }

    /// @dev Mirrors ERC-7579 `execute(bytes32 mode, bytes executionCalldata)`.
    function execute(bytes32 mode, bytes calldata executionCalldata) external returns (bytes memory) {
        require(msg.sender == owner, "not owner");
        bytes memory hookData = IAegoraPolicyModuleHook(hook).preCheck(msg.sender, 0, msg.data);
        (address target, uint256 value, bytes memory callData) = _decodeSingle(executionCalldata);
        (bool ok, bytes memory ret) = target.call{value: value}(callData);
        require(ok, "call failed");
        IAegoraPolicyModuleHook(hook).postCheck(hookData);
        mode;
        return ret;
    }

    function _decodeSingle(bytes calldata exec)
        internal
        pure
        returns (address target, uint256 value, bytes memory callData)
    {
        require(exec.length >= 52, "short exec");
        target = address(bytes20(exec[0:20]));
        value = uint256(bytes32(exec[20:52]));
        callData = exec[52:];
    }

    receive() external payable {}
}
