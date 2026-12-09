// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";

abstract contract AegoraTestBase is Test {
    bytes32 internal constant WORKSPACE = keccak256("workspace:acme");
    bytes32 internal constant OTHER_WORKSPACE = keccak256("workspace:globex");
    bytes32 internal constant AGENT = keccak256("agent:buyer-1");
    bytes32 internal constant PROVIDER = keccak256("provider:api-x");
    bytes32 internal constant POLICY_HASH = keccak256("policy:v1");

    uint256 internal constant APPROVER_A_KEY = 0xA11CE;
    uint256 internal constant APPROVER_B_KEY = 0xB0B;
    uint256 internal constant APPROVER_C_KEY = 0xC0DE;

    address internal admin = makeAddr("admin");
    address internal registrar = makeAddr("registrar");
    address internal authorizer = makeAddr("authorizer");
    address internal settler = makeAddr("settler");
    address internal executor = makeAddr("executor");
    address internal fundManager = makeAddr("fundManager");
    address internal pauser = makeAddr("pauser");
    address internal evidenceAnchor = makeAddr("evidenceAnchor");
    address internal disputeResolver = makeAddr("disputeResolver");
    address internal payTo = makeAddr("payTo");
    address internal stranger = makeAddr("stranger");

    /// @dev Signs `digest` with each key and returns signatures sorted by ascending signer address.
    function _sortedApprovals(uint256[] memory keys, bytes32 digest) internal returns (bytes[] memory raw) {
        uint256 n = keys.length;
        address[] memory addrs = new address[](n);
        raw = new bytes[](n);
        for (uint256 i; i < n; ++i) {
            addrs[i] = vm.addr(keys[i]);
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(keys[i], digest);
            raw[i] = abi.encodePacked(r, s, v);
        }
        for (uint256 i = 1; i < n; ++i) {
            uint256 j = i;
            while (j > 0 && addrs[j - 1] > addrs[j]) {
                (addrs[j - 1], addrs[j]) = (addrs[j], addrs[j - 1]);
                (raw[j - 1], raw[j]) = (raw[j], raw[j - 1]);
                --j;
            }
        }
    }
}
