// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {DeployProtocolV2} from "../../script/DeployProtocolV2.s.sol";
import {VerifyDeployment} from "../../script/VerifyDeployment.s.sol";
import {AegoraRegistry} from "../../src/AegoraRegistry.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";

/// @dev Sets role env vars and calls `run()` in one transaction so parallel `forge test` jobs cannot race on `vm.setEnv`.
contract DeploymentEnvRunner is Test {
    function runDeploy(
        uint256 deployerKey,
        address admin,
        address registrar,
        address authorizer,
        address executor,
        address fundManager,
        address pauser,
        address evidenceAnchor,
        address disputeResolver
    ) external returns (string memory) {
        DeployProtocolV2.Roles memory roles = DeployProtocolV2.Roles({
            admin: admin,
            registrar: registrar,
            authorizer: authorizer,
            executor: executor,
            fundManager: fundManager,
            pauser: pauser,
            evidenceAnchor: evidenceAnchor,
            disputeResolver: disputeResolver
        });
        return new DeployProtocolV2().runWithRoles(roles, deployerKey);
    }
}

contract DeploymentVerificationTest is Test {
    address internal admin = makeAddr("admin");
    address internal registrar = makeAddr("registrar");
    address internal authorizer = makeAddr("authorizer");
    address internal executor = makeAddr("executor");
    address internal fundManager = makeAddr("fundManager");
    address internal pauser = makeAddr("pauser");
    address internal evidence = makeAddr("evidence");
    address internal dispute = makeAddr("dispute");
    uint256 internal deployerKey = 0xD3B0;

    string internal manifestPath;

    function _runDeploy(address registrarAddr, address authorizerAddr) internal returns (string memory) {
        return new DeploymentEnvRunner()
            .runDeploy(
                deployerKey, admin, registrarAddr, authorizerAddr, executor, fundManager, pauser, evidence, dispute
            );
    }

    function test_deployThenVerifyHasNoFailures() public {
        vm.chainId(31337);
        manifestPath = _runDeploy(registrar, authorizer);

        string[] memory failures = new VerifyDeployment().verify(manifestPath);
        assertEq(failures.length, 0);
    }

    function test_deployRefusesRoleCollision() public {
        vm.chainId(31337);
        DeploymentEnvRunner runner = new DeploymentEnvRunner();
        vm.expectRevert(DeployProtocolV2.RoleCollision.selector);
        runner.runDeploy(deployerKey, admin, registrar, registrar, executor, fundManager, pauser, evidence, dispute);
    }

    function test_deployRefusesUnsupportedChain() public {
        vm.chainId(1);
        DeploymentEnvRunner runner = new DeploymentEnvRunner();
        vm.expectRevert(abi.encodeWithSelector(DeployProtocolV2.UnsupportedChain.selector, uint256(1)));
        runner.runDeploy(deployerKey, admin, registrar, authorizer, executor, fundManager, pauser, evidence, dispute);
    }

    function test_deployRefusesZeroAdmin() public {
        vm.chainId(31337);
        DeploymentEnvRunner runner = new DeploymentEnvRunner();
        vm.expectRevert(abi.encodeWithSelector(DeployProtocolV2.ZeroRoleAddress.selector, "admin"));
        runner.runDeploy(
            deployerKey, address(0), registrar, authorizer, executor, fundManager, pauser, evidence, dispute
        );
    }

    function test_deployRefusesZeroDisputeResolver() public {
        vm.chainId(31337);
        DeploymentEnvRunner runner = new DeploymentEnvRunner();
        vm.expectRevert(abi.encodeWithSelector(DeployProtocolV2.ZeroRoleAddress.selector, "disputeResolver"));
        runner.runDeploy(deployerKey, admin, registrar, authorizer, executor, fundManager, pauser, evidence, address(0));
    }

    function test_verifyDetectsPostDeployRoleCollision() public {
        vm.chainId(31337);
        manifestPath = _runDeploy(registrar, authorizer);

        address registryAddr = _readAddress(manifestPath, "AegoraRegistry");
        AegoraRegistry registry = AegoraRegistry(registryAddr);
        address manifestAdmin =
            vm.parseJsonAddress(vm.readFile(manifestPath), ".roles.AegoraRegistry.DEFAULT_ADMIN_ROLE");
        vm.startPrank(manifestAdmin);
        registry.grantRole(registry.REGISTRAR_ROLE(), authorizer);
        vm.stopPrank();

        string[] memory failures = new VerifyDeployment().verify(manifestPath);
        assertGt(failures.length, 0);
    }

    function test_verifyDetectsTimelockWithoutAdminOnRegistry() public {
        vm.chainId(31337);
        manifestPath = _runDeploy(registrar, authorizer);

        address timelock = _readAddress(manifestPath, "TimelockController");
        address registryAddr = _readAddress(manifestPath, "AegoraRegistry");
        vm.prank(timelock);
        AegoraRegistry(registryAddr).renounceRole(bytes32(0), timelock);

        string[] memory failures = new VerifyDeployment().verify(manifestPath);
        assertEq(failures.length, 1);
        assertEq(failures[0], "TimelockController lacks DEFAULT_ADMIN_ROLE on AegoraRegistry");
    }

    function test_manifestContainsAllRolesAndAddresses() public {
        vm.chainId(31337);
        manifestPath = _runDeploy(registrar, authorizer);

        string memory json = vm.readFile(manifestPath);

        assertGt(vm.parseJsonUint(json, ".schemaVersion"), 0);
        assertEq(vm.parseJsonUint(json, ".chainId"), 31337);
        assertGt(bytes(vm.parseJsonString(json, ".networkName")).length, 0);
        assertTrue(vm.parseJsonAddress(json, ".deployer") != address(0));
        address settlementAsset = vm.parseJsonAddress(json, ".settlementAsset");
        assertTrue(settlementAsset != address(0));
        assertTrue(AegoraRegistry(_readAddress(manifestPath, "AegoraRegistry")).isAssetAllowed(settlementAsset));

        _assertContractAddress(json, "AegoraRegistry");
        _assertContractAddress(json, "AegoraEvidenceRegistry");
        _assertContractAddress(json, "AegoraPaymentManager");
        _assertContractAddress(json, "AegoraSpendVault");
        _assertContractAddress(json, "AegoraEscrowHook");
        _assertContractAddress(json, "Aegora7702Executor");
        _assertContractAddress(json, "AegoraPolicyModule");

        _assertRoleAddress(json, "AegoraRegistry", "REGISTRAR_ROLE");
        _assertRoleAddress(json, "AegoraRegistry", "PAUSER_ROLE");
        _assertRoleAddress(json, "AegoraRegistry", "DEFAULT_ADMIN_ROLE");
        _assertRoleAddress(json, "AegoraPaymentManager", "AUTHORIZER_ROLE");
        _assertRoleAddress(json, "AegoraPaymentManager", "SETTLER_ROLE");
        _assertRoleAddress(json, "AegoraPaymentManager", "PAUSER_ROLE");
        _assertRoleAddress(json, "AegoraSpendVault", "EXECUTOR_ROLE");
        _assertRoleAddress(json, "AegoraSpendVault", "FUND_MANAGER_ROLE");
        _assertRoleAddress(json, "AegoraSpendVault", "PAUSER_ROLE");
        _assertRoleAddress(json, "AegoraEvidenceRegistry", "EVIDENCE_ANCHOR_ROLE");
        _assertRoleAddress(json, "AegoraEvidenceRegistry", "PAUSER_ROLE");
        _assertRoleAddress(json, "AegoraEscrowHook", "DISPUTE_RESOLVER_ROLE");
        _assertRoleAddress(json, "AegoraEscrowHook", "PAUSER_ROLE");
        _assertRoleAddress(json, "TimelockController", "PROPOSER_ROLE");
        _assertRoleAddress(json, "TimelockController", "EXECUTOR_ROLE");
    }

    function test_verifyDetectsTimelockMissingProposer() public {
        vm.chainId(31337);
        manifestPath = _runDeploy(registrar, authorizer);

        address timelock = _readAddress(manifestPath, "TimelockController");
        bytes32 proposerRole = keccak256("PROPOSER_ROLE");
        vm.prank(admin);
        IAccessControl(timelock).renounceRole(proposerRole, admin);

        string[] memory failures = new VerifyDeployment().verify(manifestPath);
        assertEq(failures.length, 1);
        assertEq(failures[0], "TimelockController proposer missing PROPOSER_ROLE");
    }

    function _assertContractAddress(string memory json, string memory name) internal pure {
        address addr = vm.parseJsonAddress(json, string.concat(".contracts.", name));
        assertTrue(addr != address(0), string.concat("missing contract ", name));
    }

    function _assertRoleAddress(string memory json, string memory contractName, string memory role) internal pure {
        address addr = vm.parseJsonAddress(json, string.concat(".roles.", contractName, ".", role));
        assertTrue(addr != address(0), string.concat("missing role ", contractName, ".", role));
    }

    function _readAddress(string memory path, string memory key) internal view returns (address) {
        string memory json = vm.readFile(path);
        return vm.parseJsonAddress(json, string.concat(".contracts.", key));
    }
}
