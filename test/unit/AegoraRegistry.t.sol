// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AegoraTestBase} from "../helpers/AegoraTestBase.sol";
import {AegoraRegistry} from "../../src/AegoraRegistry.sol";
import {IAegoraRegistry} from "../../src/interfaces/IAegoraRegistry.sol";
import {MockERC20} from "../../script/mocks/MockERC20.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";

contract AegoraRegistryAgentsTest is AegoraTestBase {
    AegoraRegistry internal registry;
    MockERC20 internal usdc;

    function setUp() public {
        registry = new AegoraRegistry(admin);
        usdc = new MockERC20("Mock USDC", "mUSDC", 6);
        vm.startPrank(admin);
        registry.grantRole(registry.REGISTRAR_ROLE(), registrar);
        registry.grantRole(registry.PAUSER_ROLE(), pauser);
        registry.setAssetAllowed(address(usdc), true);
        vm.stopPrank();
    }

    function test_registerAgent_setsActiveAndWorkspace() public {
        vm.prank(registrar);
        registry.registerAgent(WORKSPACE, AGENT, keccak256("meta"));
        IAegoraRegistry.AgentRecord memory a = registry.getAgent(AGENT);
        assertEq(a.workspaceId, WORKSPACE);
        assertEq(uint8(a.status), uint8(IAegoraRegistry.EntityStatus.Active));
    }

    function test_registerAgent_revertsOnZeroWorkspace() public {
        vm.prank(registrar);
        vm.expectRevert(AegoraRegistry.ZeroId.selector);
        registry.registerAgent(bytes32(0), AGENT, keccak256("meta"));
    }

    function test_registerAgent_revertsOnDuplicate() public {
        vm.startPrank(registrar);
        registry.registerAgent(WORKSPACE, AGENT, keccak256("meta"));
        vm.expectRevert(abi.encodeWithSelector(AegoraRegistry.AgentAlreadyRegistered.selector, AGENT));
        registry.registerAgent(WORKSPACE, AGENT, keccak256("meta"));
        vm.stopPrank();
    }

    function test_registerAgent_revertsWithoutRegistrarRole() public {
        bytes32 registrarRole = registry.REGISTRAR_ROLE();
        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, stranger, registrarRole)
        );
        registry.registerAgent(WORKSPACE, AGENT, keccak256("meta"));
    }

    function test_revokedIsTerminal() public {
        vm.startPrank(registrar);
        registry.registerAgent(WORKSPACE, AGENT, keccak256("meta"));
        registry.setAgentStatus(AGENT, IAegoraRegistry.EntityStatus.Revoked);
        vm.expectRevert(abi.encodeWithSelector(AegoraRegistry.AgentRevokedTerminal.selector, AGENT));
        registry.setAgentStatus(AGENT, IAegoraRegistry.EntityStatus.Active);
        vm.stopPrank();
    }

    function test_setAgentAssetLimits_rejectsAutonomousAboveHard() public {
        vm.startPrank(registrar);
        registry.registerAgent(WORKSPACE, AGENT, keccak256("meta"));
        vm.expectRevert(abi.encodeWithSelector(AegoraRegistry.AutonomousAboveHardLimit.selector, 2, 1));
        registry.setAgentAssetLimits(AGENT, address(usdc), 1, 2);
        vm.stopPrank();
    }

    function test_setAgentAssetLimits_requiresAllowedAsset() public {
        MockERC20 other = new MockERC20("Other", "OTH", 18);
        vm.startPrank(registrar);
        registry.registerAgent(WORKSPACE, AGENT, keccak256("meta"));
        vm.expectRevert(abi.encodeWithSelector(AegoraRegistry.AssetNotAllowed.selector, address(other)));
        registry.setAgentAssetLimits(AGENT, address(other), 10, 1);
        vm.stopPrank();
    }

    function test_pause_blocksRegistrarWritesButNotRevocation() public {
        vm.prank(registrar);
        registry.registerAgent(WORKSPACE, AGENT, keccak256("meta"));
        vm.prank(pauser);
        registry.pause();

        vm.prank(registrar);
        vm.expectRevert(abi.encodeWithSelector(Pausable.EnforcedPause.selector));
        registry.setAgentAssetLimits(AGENT, address(usdc), 10, 1);

        vm.prank(registrar);
        registry.setAgentStatus(AGENT, IAegoraRegistry.EntityStatus.Revoked);
        assertEq(uint8(registry.getAgent(AGENT).status), uint8(IAegoraRegistry.EntityStatus.Revoked));
    }

    function test_setAssetAllowed_rejectsZeroAddress() public {
        vm.prank(admin);
        vm.expectRevert(AegoraRegistry.ZeroAddress.selector);
        registry.setAssetAllowed(address(0), true);
    }

    function test_allowlists_areAdminOnly() public {
        bytes32 adminRole = registry.DEFAULT_ADMIN_ROLE();
        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, stranger, adminRole)
        );
        registry.setHookAllowed(makeAddr("hook"), true);
    }
}

contract AegoraRegistryProvidersPoliciesTest is AegoraTestBase {
    AegoraRegistry internal registry;

    function setUp() public {
        registry = new AegoraRegistry(admin);
        vm.startPrank(admin);
        registry.grantRole(registry.REGISTRAR_ROLE(), registrar);
        registry.grantRole(registry.PAUSER_ROLE(), pauser);
        vm.stopPrank();
        vm.startPrank(registrar);
        registry.registerAgent(WORKSPACE, AGENT, keccak256("meta"));
        vm.stopPrank();
    }

    function test_sameProviderIdInTwoWorkspacesIsIsolated() public {
        vm.startPrank(registrar);
        registry.registerProvider(WORKSPACE, PROVIDER, payTo, keccak256("p1"));
        registry.registerProvider(OTHER_WORKSPACE, PROVIDER, stranger, keccak256("p2"));
        vm.stopPrank();

        IAegoraRegistry.ProviderRecord memory a = registry.getProvider(WORKSPACE, PROVIDER);
        IAegoraRegistry.ProviderRecord memory b = registry.getProvider(OTHER_WORKSPACE, PROVIDER);
        assertEq(a.payTo, payTo);
        assertEq(b.payTo, stranger);
        assertEq(a.workspaceId, WORKSPACE);
        assertEq(b.workspaceId, OTHER_WORKSPACE);
    }

    function test_registerProvider_rejectsZeroPayTo() public {
        vm.prank(registrar);
        vm.expectRevert(AegoraRegistry.ZeroPayTo.selector);
        registry.registerProvider(WORKSPACE, PROVIDER, address(0), keccak256("p"));
    }

    function test_setProviderPayTo_rejectsRevokedProvider() public {
        vm.startPrank(registrar);
        registry.registerProvider(WORKSPACE, PROVIDER, payTo, keccak256("p"));
        registry.setProviderStatus(WORKSPACE, PROVIDER, IAegoraRegistry.EntityStatus.Revoked);
        vm.expectRevert(abi.encodeWithSelector(AegoraRegistry.ProviderRevokedTerminal.selector, PROVIDER));
        registry.setProviderPayTo(WORKSPACE, PROVIDER, stranger);
        vm.stopPrank();
    }

    function test_anchorPolicy_requiresStrictlyIncreasingVersion() public {
        vm.startPrank(registrar);
        registry.anchorPolicy(AGENT, POLICY_HASH, 1, 0);
        vm.expectRevert(abi.encodeWithSelector(AegoraRegistry.PolicyVersionNotIncreasing.selector, 1, 1));
        registry.anchorPolicy(AGENT, keccak256("policy:v1b"), 1, 0);
        registry.anchorPolicy(AGENT, keccak256("policy:v2"), 2, 0);
        vm.stopPrank();
        assertEq(registry.getPolicy(AGENT).version, 2);
    }

    function test_anchorPolicy_rejectsPastExpiry() public {
        vm.prank(registrar);
        vm.expectRevert(abi.encodeWithSelector(AegoraRegistry.InvalidPolicyExpiry.selector, uint64(block.timestamp)));
        registry.anchorPolicy(AGENT, POLICY_HASH, 1, uint64(block.timestamp));
    }

    function test_isPolicyActive_falseAfterExpiryAndRevocation() public {
        vm.startPrank(registrar);
        registry.anchorPolicy(AGENT, POLICY_HASH, 1, uint64(block.timestamp + 1 days));
        vm.stopPrank();
        assertTrue(registry.isPolicyActive(AGENT));
        vm.warp(block.timestamp + 2 days);
        assertFalse(registry.isPolicyActive(AGENT));
    }

    function test_revokePolicy_isNotPausedGated() public {
        vm.prank(registrar);
        registry.anchorPolicy(AGENT, POLICY_HASH, 1, 0);
        vm.prank(pauser);
        registry.pause();
        vm.prank(registrar);
        registry.revokePolicy(AGENT);
        assertFalse(registry.isPolicyActive(AGENT));
    }

    function test_anchorPolicy_rejectsReanchorAfterRevocation() public {
        vm.startPrank(registrar);
        registry.anchorPolicy(AGENT, POLICY_HASH, 1, 0);
        registry.revokePolicy(AGENT);
        vm.expectRevert(abi.encodeWithSelector(AegoraRegistry.PolicyIsRevoked.selector, AGENT));
        registry.anchorPolicy(AGENT, keccak256("policy:v2"), 2, 0);
        vm.stopPrank();
        assertFalse(registry.isPolicyActive(AGENT));
    }

    function test_setWorkspaceApprover_rejectsZeroApprover() public {
        vm.prank(registrar);
        vm.expectRevert(AegoraRegistry.ZeroAddress.selector);
        registry.setWorkspaceApprover(WORKSPACE, address(0), true);
    }

    function test_setWorkspaceApprovalThreshold_rejectsZero() public {
        vm.prank(registrar);
        vm.expectRevert(AegoraRegistry.InvalidThreshold.selector);
        registry.setWorkspaceApprovalThreshold(WORKSPACE, 0);
    }

    function test_approverAndThresholdRoundTrip() public {
        vm.startPrank(registrar);
        registry.setWorkspaceApprover(WORKSPACE, stranger, true);
        registry.setWorkspaceApprovalThreshold(WORKSPACE, 2);
        vm.stopPrank();
        assertTrue(registry.isWorkspaceApprover(WORKSPACE, stranger));
        assertFalse(registry.isWorkspaceApprover(OTHER_WORKSPACE, stranger));
        assertEq(registry.getWorkspaceApprovalThreshold(WORKSPACE), 2);
    }
}
