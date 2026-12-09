// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AegoraTestBase} from "../helpers/AegoraTestBase.sol";
import {AegoraRegistry} from "../../src/AegoraRegistry.sol";
import {IAegoraRegistry} from "../../src/interfaces/IAegoraRegistry.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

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
        vm.prank(stranger);
        vm.expectRevert();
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
        vm.expectRevert();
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
        vm.prank(stranger);
        vm.expectRevert();
        registry.setHookAllowed(makeAddr("hook"), true);
    }
}
