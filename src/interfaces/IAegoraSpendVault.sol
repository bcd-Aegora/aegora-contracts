// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

interface IAegoraSpendVault {
    function refundFromHook(bytes32 agentId, address asset, uint256 amount) external;
}
