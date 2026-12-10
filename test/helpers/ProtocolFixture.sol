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
import {MockERC20} from "../../script/mocks/MockERC20.sol";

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
        return _paramsForAgent(AGENT, id, asset, amount, hook, hookDataHash);
    }

    function _paramsForAgent(
        bytes32 agentId,
        bytes32 id,
        address asset,
        uint256 amount,
        address hook,
        bytes32 hookDataHash
    ) internal view returns (IAegoraPaymentManager.AuthorizationParams memory p) {
        p = IAegoraPaymentManager.AuthorizationParams({
                paymentId: id,
                workspaceId: WORKSPACE,
                agentId: agentId,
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

    function authorizeAutonomousForAgentPublic(bytes32 agentId, bytes32 id, uint256 amount) external {
        bytes[] memory none = new bytes[](0);
        vm.prank(authorizer);
        pm.authorize(_paramsForAgent(agentId, id, address(usdc), amount, address(0), bytes32(0)), none);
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

    function authorizeWithoutApprovalsForAgentPublic(bytes32 agentId, bytes32 id, uint256 amount) external {
        bytes[] memory none = new bytes[](0);
        vm.prank(authorizer);
        pm.authorize(_paramsForAgent(agentId, id, address(usdc), amount, address(0), bytes32(0)), none);
    }

    function executePaymentPublic(bytes32 paymentId, uint256 amountBaseUnits) external {
        _executePaymentForAgent(AGENT, paymentId, amountBaseUnits);
    }

    function executePaymentForAgentPublic(bytes32 agentId, bytes32 paymentId, uint256 amountBaseUnits) external {
        _executePaymentForAgent(agentId, paymentId, amountBaseUnits);
    }

    function _executePaymentForAgent(bytes32 agentId, bytes32 paymentId, uint256 amountBaseUnits) internal {
        vm.prank(executor);
        vault.executePayment(paymentId, agentId, address(usdc), payTo, amountBaseUnits, address(0), "");
    }

    function revokeAgentPublic() external {
        _revokeAgentFor(AGENT);
    }

    function revokeAgentForAgentPublic(bytes32 agentId) external {
        _revokeAgentFor(agentId);
    }

    function _revokeAgentFor(bytes32 agentId) internal {
        vm.prank(pauser);
        vault.revokeAgent(agentId);
    }

    function pauseAgentPublic() external {
        _pauseAgentFor(AGENT);
    }

    function pauseAgentForAgentPublic(bytes32 agentId) external {
        _pauseAgentFor(agentId);
    }

    function _pauseAgentFor(bytes32 agentId) internal {
        vm.prank(registrar);
        registry.setAgentStatus(agentId, IAegoraRegistry.EntityStatus.Paused);
    }

    function withdrawPublic(uint256 amount) external {
        _withdrawForAgent(AGENT, amount);
    }

    function withdrawForAgentPublic(bytes32 agentId, uint256 amount) external {
        _withdrawForAgent(agentId, amount);
    }

    function _withdrawForAgent(bytes32 agentId, uint256 amount) internal {
        vm.prank(fundManager);
        vault.withdraw(agentId, address(usdc), stranger, amount);
    }

    function registerInvariantAgentPublic(bytes32 agentId) external {
        vm.startPrank(registrar);
        registry.registerAgent(WORKSPACE, agentId, keccak256(abi.encode("invariant-agent-meta", agentId)));
        registry.setAgentAssetLimits(agentId, address(usdc), HARD_LIMIT, AUTONOMOUS_LIMIT);
        registry.setAgentAssetLimits(agentId, address(eurc), HARD_LIMIT, AUTONOMOUS_LIMIT);
        registry.anchorPolicy(agentId, POLICY_HASH, 1, 0);
        vm.stopPrank();

        vm.prank(fundManager);
        vault.setDailyLimit(agentId, address(usdc), 1_500e6);
    }
}
