// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AegoraTestBase} from "./AegoraTestBase.sol";
import {AegoraRegistry} from "../../src/AegoraRegistry.sol";
import {AegoraEvidenceRegistry} from "../../src/AegoraEvidenceRegistry.sol";
import {AegoraPaymentManager} from "../../src/AegoraPaymentManager.sol";
import {AegoraSpendVault} from "../../src/AegoraSpendVault.sol";
import {AegoraEscrowHook} from "../../src/hooks/AegoraEscrowHook.sol";
import {IAegoraRegistry} from "../../src/interfaces/IAegoraRegistry.sol";
import {IAegoraPaymentManager} from "../../src/interfaces/IAegoraPaymentManager.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

/// @dev Deploys and wires the core protocol. Later tasks extend this with escrow, executor and module.
abstract contract ProtocolFixture is AegoraTestBase {
    uint256 public constant HARD_LIMIT = 1_000e6;
    uint256 public constant AUTONOMOUS_LIMIT = 100e6;

    AegoraRegistry public registry;
    AegoraEvidenceRegistry internal evidence;
    AegoraPaymentManager public pm;
    AegoraSpendVault public vault;
    AegoraEscrowHook internal escrow;
    MockERC20 public usdc;
    MockERC20 internal eurc;

    function _deployCore() internal {
        registry = new AegoraRegistry(admin);
        evidence = new AegoraEvidenceRegistry(admin);
        pm = new AegoraPaymentManager(admin, address(registry));
        vault = new AegoraSpendVault(admin, address(registry), address(pm));
        usdc = new MockERC20("Mock USDC", "mUSDC", 6);
        eurc = new MockERC20("Mock EURC", "mEURC", 6);

        vm.startPrank(admin);
        registry.grantRole(registry.REGISTRAR_ROLE(), registrar);
        registry.grantRole(registry.PAUSER_ROLE(), pauser);
        evidence.grantRole(evidence.EVIDENCE_ANCHOR_ROLE(), evidenceAnchor);
        pm.grantRole(pm.AUTHORIZER_ROLE(), authorizer);
        pm.grantRole(pm.SETTLER_ROLE(), address(vault));
        pm.grantRole(pm.PAUSER_ROLE(), pauser);
        vault.grantRole(vault.EXECUTOR_ROLE(), executor);
        vault.grantRole(vault.FUND_MANAGER_ROLE(), fundManager);
        vault.grantRole(vault.PAUSER_ROLE(), pauser);
        registry.setAssetAllowed(address(usdc), true);
        registry.setAssetAllowed(address(eurc), true);
        vm.stopPrank();

        vm.startPrank(registrar);
        registry.registerAgent(WORKSPACE, AGENT, keccak256("meta"));
        registry.setAgentAssetLimits(AGENT, address(usdc), HARD_LIMIT, AUTONOMOUS_LIMIT);
        registry.setAgentAssetLimits(AGENT, address(eurc), HARD_LIMIT, AUTONOMOUS_LIMIT);
        registry.registerProvider(WORKSPACE, PROVIDER, payTo, keccak256("provider"));
        registry.anchorPolicy(AGENT, POLICY_HASH, 1, 0);
        registry.setWorkspaceApprover(WORKSPACE, vm.addr(APPROVER_A_KEY), true);
        registry.setWorkspaceApprover(WORKSPACE, vm.addr(APPROVER_B_KEY), true);
        registry.setWorkspaceApprover(WORKSPACE, vm.addr(APPROVER_C_KEY), true);
        registry.setWorkspaceApprovalThreshold(WORKSPACE, 2);
        vm.stopPrank();

        vm.prank(fundManager);
        vault.setDailyLimit(AGENT, address(usdc), 500e6);

        escrow = new AegoraEscrowHook(admin, address(registry), address(vault));
        vm.startPrank(admin);
        registry.setHookAllowed(address(escrow), true);
        escrow.grantRole(escrow.DISPUTE_RESOLVER_ROLE(), disputeResolver);
        escrow.grantRole(escrow.PAUSER_ROLE(), pauser);
        vm.stopPrank();
    }

    function _params(bytes32 id, address asset, uint256 amount, address hook, bytes32 hookDataHash)
        internal
        view
        returns (IAegoraPaymentManager.AuthorizationParams memory p)
    {
        p = IAegoraPaymentManager.AuthorizationParams({
            paymentId: id,
            workspaceId: WORKSPACE,
            agentId: AGENT,
            providerId: PROVIDER,
            payTo: payTo,
            asset: asset,
            amountBaseUnits: amount,
            policyHash: POLICY_HASH,
            policyVersion: 1,
            requestFingerprint: keccak256(abi.encode(id)),
            approvalRef: bytes32(0),
            hook: hook,
            hookDataHash: hookDataHash,
            expiresAt: uint64(vm.getBlockTimestamp() + 1 days),
            requiresApproval: false
        });
    }

    /// @dev Authorizes an autonomous payment (amount <= autonomous limit, no approvals).
    function _authorizeAutonomous(bytes32 id, address asset, uint256 amount, address hook, bytes32 hookDataHash)
        internal
    {
        bytes[] memory none = new bytes[](0);
        vm.prank(authorizer);
        pm.authorize(_params(id, asset, amount, hook, hookDataHash), none);
    }

    /// @dev Authorizes a payment above the autonomous limit with two of three approver signatures.
    function _authorizeApproved(bytes32 id, address asset, uint256 amount) internal {
        _authorizeApprovedFull(id, amount, address(0), bytes32(0));
    }

    /// @dev Like `_authorizeApproved`, but with a hook and hook-data hash bound into the approval.
    function _authorizeApprovedFull(bytes32 id, uint256 amount, address hook, bytes32 hookDataHash) internal {
        IAegoraPaymentManager.AuthorizationParams memory p = _params(id, address(usdc), amount, hook, hookDataHash);
        uint256[] memory keys = new uint256[](2);
        keys[0] = APPROVER_A_KEY;
        keys[1] = APPROVER_B_KEY;
        bytes[] memory sigs = _sortedApprovals(keys, pm.hashPaymentApproval(p));
        vm.prank(authorizer);
        pm.authorize(p, sigs);
    }

    function authorizeAutonomousPublic(bytes32 id, uint256 amount) external {
        _authorizeAutonomous(id, address(usdc), amount, address(0), bytes32(0));
    }

    function paramsPublic(bytes32 id, uint256 amount)
        external
        view
        returns (IAegoraPaymentManager.AuthorizationParams memory)
    {
        return _params(id, address(usdc), amount, address(0), bytes32(0));
    }

    function authorizeWithoutApprovalsPublic(bytes32 id, uint256 amount) external {
        bytes[] memory none = new bytes[](0);
        vm.prank(authorizer);
        pm.authorize(_params(id, address(usdc), amount, address(0), bytes32(0)), none);
    }

    function executePaymentPublic(bytes32 paymentId, uint256 amountBaseUnits) external {
        vm.prank(executor);
        vault.executePayment(paymentId, AGENT, address(usdc), payTo, amountBaseUnits, address(0), "");
    }

    function revokeAgentPublic() external {
        vm.prank(pauser);
        vault.revokeAgent(AGENT);
    }

    function pauseAgentPublic() external {
        vm.prank(registrar);
        registry.setAgentStatus(AGENT, IAegoraRegistry.EntityStatus.Paused);
    }

    function withdrawPublic(uint256 amount) external {
        vm.prank(fundManager);
        vault.withdraw(AGENT, address(usdc), stranger, amount);
    }
}
