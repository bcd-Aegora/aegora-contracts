// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IAegoraSettlementHook} from "../../src/interfaces/IAegoraSettlementHook.sol";

/// @dev Records every onSettled call. Used to assert the vault's hook routing and the received amount.
contract MockSettlementHook is IAegoraSettlementHook {
    struct Call {
        bytes32 paymentId;
        bytes32 workspaceId;
        bytes32 agentId;
        address payTo;
        address asset;
        uint256 amount;
        bytes hookData;
    }

    Call[] public calls;

    function onSettled(
        bytes32 paymentId,
        bytes32 workspaceId,
        bytes32 agentId,
        address payTo,
        address asset,
        uint256 amount,
        bytes calldata hookData
    ) external override {
        calls.push(Call(paymentId, workspaceId, agentId, payTo, asset, amount, hookData));
    }

    /// @notice Test-only instrumentation: number of `onSettled` calls recorded. Not part of production hook APIs.
    function callCount() external view returns (uint256) {
        return calls.length;
    }
}
