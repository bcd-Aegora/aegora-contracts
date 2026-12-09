// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

interface IAegoraSettlementHook {
    function onSettled(
        bytes32 paymentId,
        bytes32 workspaceId,
        bytes32 agentId,
        address payTo,
        address asset,
        uint256 amount,
        bytes calldata hookData
    ) external;
}
