// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script} from "forge-std/Script.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {AegoraRegistry} from "../src/AegoraRegistry.sol";
import {AegoraEvidenceRegistry} from "../src/AegoraEvidenceRegistry.sol";
import {AegoraPaymentManager} from "../src/AegoraPaymentManager.sol";
import {AegoraSpendVault} from "../src/AegoraSpendVault.sol";
import {AegoraEscrowHook} from "../src/hooks/AegoraEscrowHook.sol";
import {Aegora7702Executor} from "../src/accounts/Aegora7702Executor.sol";
import {AegoraPolicyModule} from "../src/modules/AegoraPolicyModule.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

/// @notice Deploys Protocol V2 in dependency order with deterministic CREATE2 salts and writes a manifest.
/// @dev Run locally: `forge script script/DeployProtocolV2.s.sol --rpc-url local --broadcast`.
///      Run on Base Sepolia only after explicit approval (see docs/BASE_SEPOLIA_DEPLOY.md).
contract DeployProtocolV2 is Script {
    error RoleCollision();
    error UnsupportedChain(uint256 chainId);
    /// @dev A zero role address would hand governance or an operational role to nobody (e.g. a zero admin
    ///      becomes the timelock's only proposer and executor, and the deployer then renounces admin).
    error ZeroRoleAddress(string role);

    bytes32 internal constant SALT_REGISTRY = keccak256("aegora.v2.Registry");
    bytes32 internal constant SALT_EVIDENCE = keccak256("aegora.v2.EvidenceRegistry");
    bytes32 internal constant SALT_PAYMENT_MANAGER = keccak256("aegora.v2.PaymentManager");
    bytes32 internal constant SALT_SPEND_VAULT = keccak256("aegora.v2.SpendVault");
    bytes32 internal constant SALT_ESCROW_HOOK = keccak256("aegora.v2.EscrowHook");
    bytes32 internal constant SALT_7702_EXECUTOR = keccak256("aegora.v2.7702Executor");
    bytes32 internal constant SALT_POLICY_MODULE = keccak256("aegora.v2.PolicyModule");
    bytes32 internal constant SALT_TIMELOCK = keccak256("aegora.v2.TimelockController");

    address internal constant BASE_SEPOLIA_USDC = 0x036CbD53842c5426634e7929541eC2318f3dCF7e;

    struct Roles {
        address admin;
        address registrar;
        address authorizer;
        address executor;
        address fundManager;
        address pauser;
        address evidenceAnchor;
        address disputeResolver;
    }

    function run() external returns (string memory manifestPath) {
        manifestPath = runWithRoles(_readRoles(), vm.envUint("DEPLOYER_PRIVATE_KEY"));
    }

    /// @dev Used by integration tests to avoid process-global `vm.setEnv` races when `forge test` runs in parallel.
    function runWithRoles(Roles memory r, uint256 deployerKey) public returns (string memory manifestPath) {
        address deployer = vm.addr(deployerKey);
        _assertNonZeroRoles(r);
        _assertSeparation(r);

        (string memory networkName, bool isLocal) = _network();
        address settlementAsset;

        vm.startBroadcast(deployerKey);

        AegoraRegistry registry = new AegoraRegistry{salt: SALT_REGISTRY}(deployer);
        AegoraEvidenceRegistry evidence = new AegoraEvidenceRegistry{salt: SALT_EVIDENCE}(deployer);
        AegoraPaymentManager pm = new AegoraPaymentManager{salt: SALT_PAYMENT_MANAGER}(deployer, address(registry));
        AegoraSpendVault vault = new AegoraSpendVault{salt: SALT_SPEND_VAULT}(deployer, address(registry), address(pm));
        AegoraEscrowHook escrow =
            new AegoraEscrowHook{salt: SALT_ESCROW_HOOK}(deployer, address(registry), address(vault));
        Aegora7702Executor executorImpl = new Aegora7702Executor{salt: SALT_7702_EXECUTOR}();
        AegoraPolicyModule module = new AegoraPolicyModule{salt: SALT_POLICY_MODULE}();

        address[] memory proposers = new address[](1);
        proposers[0] = r.admin;
        address[] memory executors = new address[](1);
        executors[0] = r.admin;
        uint256 minDelay = isLocal ? 0 : 2 days;
        TimelockController timelock =
            new TimelockController{salt: SALT_TIMELOCK}(minDelay, proposers, executors, address(0));

        registry.grantRole(registry.REGISTRAR_ROLE(), r.registrar);
        registry.grantRole(registry.PAUSER_ROLE(), r.pauser);
        evidence.grantRole(evidence.EVIDENCE_ANCHOR_ROLE(), r.evidenceAnchor);
        evidence.grantRole(evidence.PAUSER_ROLE(), r.pauser);
        pm.grantRole(pm.AUTHORIZER_ROLE(), r.authorizer);
        pm.grantRole(pm.SETTLER_ROLE(), address(vault));
        pm.grantRole(pm.PAUSER_ROLE(), r.pauser);
        vault.grantRole(vault.EXECUTOR_ROLE(), r.executor);
        vault.grantRole(vault.FUND_MANAGER_ROLE(), r.fundManager);
        vault.grantRole(vault.PAUSER_ROLE(), r.pauser);
        escrow.grantRole(escrow.DISPUTE_RESOLVER_ROLE(), r.disputeResolver);
        escrow.grantRole(escrow.PAUSER_ROLE(), r.pauser);

        registry.setHookAllowed(address(escrow), true);

        if (isLocal) {
            MockERC20 usdc = new MockERC20("Mock USDC", "mUSDC", 6);
            MockERC20 eurc = new MockERC20("Mock EURC", "mEURC", 6);
            settlementAsset = address(usdc);
            registry.setAssetAllowed(address(usdc), true);
            registry.setAssetAllowed(address(eurc), true);
        } else {
            settlementAsset = BASE_SEPOLIA_USDC;
            registry.setAssetAllowed(BASE_SEPOLIA_USDC, true);
        }

        _handOffAdmin(address(registry), address(timelock), deployer);
        _handOffAdmin(address(evidence), address(timelock), deployer);
        _handOffAdmin(address(pm), address(timelock), deployer);
        _handOffAdmin(address(vault), address(timelock), deployer);
        _handOffAdmin(address(escrow), address(timelock), deployer);

        vm.stopBroadcast();

        manifestPath = _writeManifest(
            networkName,
            deployer,
            settlementAsset,
            r,
            registry,
            evidence,
            pm,
            vault,
            escrow,
            executorImpl,
            module,
            timelock
        );
    }

    function _readRoles() internal view returns (Roles memory r) {
        r.admin = vm.envAddress("ADMIN_ADDRESS");
        r.registrar = vm.envAddress("REGISTRAR_ADDRESS");
        r.authorizer = vm.envAddress("AUTHORIZER_ADDRESS");
        r.executor = vm.envAddress("EXECUTOR_ADDRESS");
        r.fundManager = vm.envAddress("FUND_MANAGER_ADDRESS");
        r.pauser = vm.envAddress("PAUSER_ADDRESS");
        r.evidenceAnchor = vm.envAddress("EVIDENCE_ANCHOR_ADDRESS");
        r.disputeResolver = vm.envAddress("DISPUTE_RESOLVER_ADDRESS");
    }

    function _assertNonZeroRoles(Roles memory r) internal pure {
        if (r.admin == address(0)) revert ZeroRoleAddress("admin");
        if (r.registrar == address(0)) revert ZeroRoleAddress("registrar");
        if (r.authorizer == address(0)) revert ZeroRoleAddress("authorizer");
        if (r.executor == address(0)) revert ZeroRoleAddress("executor");
        if (r.fundManager == address(0)) revert ZeroRoleAddress("fundManager");
        if (r.pauser == address(0)) revert ZeroRoleAddress("pauser");
        if (r.evidenceAnchor == address(0)) revert ZeroRoleAddress("evidenceAnchor");
        if (r.disputeResolver == address(0)) revert ZeroRoleAddress("disputeResolver");
    }

    function _assertSeparation(Roles memory r) internal pure {
        address[6] memory ops = [r.registrar, r.authorizer, r.executor, r.fundManager, r.pauser, r.evidenceAnchor];
        for (uint256 i; i < ops.length; ++i) {
            for (uint256 j = i + 1; j < ops.length; ++j) {
                if (ops[i] == ops[j]) revert RoleCollision();
            }
        }
    }

    function _network() internal view returns (string memory name, bool isLocal) {
        if (block.chainid == 31337) return ("anvil", true);
        if (block.chainid == 84532) return ("baseSepolia", false);
        revert UnsupportedChain(block.chainid);
    }

    function _handOffAdmin(address target, address finalAdmin, address deployer) internal {
        IAccessControl c = IAccessControl(target);
        c.grantRole(bytes32(0), finalAdmin);
        c.renounceRole(bytes32(0), deployer);
    }

    function _writeManifest(
        string memory networkName,
        address deployer,
        address settlementAsset,
        Roles memory r,
        AegoraRegistry registry,
        AegoraEvidenceRegistry evidence,
        AegoraPaymentManager pm,
        AegoraSpendVault vault,
        AegoraEscrowHook escrow,
        Aegora7702Executor executorImpl,
        AegoraPolicyModule module,
        TimelockController timelock
    ) internal returns (string memory path) {
        string memory c = "contracts";
        vm.serializeAddress(c, "AegoraRegistry", address(registry));
        vm.serializeAddress(c, "AegoraEvidenceRegistry", address(evidence));
        vm.serializeAddress(c, "AegoraPaymentManager", address(pm));
        vm.serializeAddress(c, "AegoraSpendVault", address(vault));
        vm.serializeAddress(c, "AegoraEscrowHook", address(escrow));
        vm.serializeAddress(c, "Aegora7702Executor", address(executorImpl));
        vm.serializeAddress(c, "AegoraPolicyModule", address(module));
        string memory contractsJson = vm.serializeAddress(c, "TimelockController", address(timelock));

        string memory regRoles = "AegoraRegistry";
        vm.serializeAddress(regRoles, "REGISTRAR_ROLE", r.registrar);
        vm.serializeAddress(regRoles, "PAUSER_ROLE", r.pauser);
        string memory regJson = vm.serializeAddress(regRoles, "DEFAULT_ADMIN_ROLE", address(timelock));

        string memory pmRoles = "AegoraPaymentManager";
        vm.serializeAddress(pmRoles, "AUTHORIZER_ROLE", r.authorizer);
        vm.serializeAddress(pmRoles, "SETTLER_ROLE", address(vault));
        string memory pmJson = vm.serializeAddress(pmRoles, "PAUSER_ROLE", r.pauser);

        string memory vaultRoles = "AegoraSpendVault";
        vm.serializeAddress(vaultRoles, "EXECUTOR_ROLE", r.executor);
        vm.serializeAddress(vaultRoles, "FUND_MANAGER_ROLE", r.fundManager);
        string memory vaultJson = vm.serializeAddress(vaultRoles, "PAUSER_ROLE", r.pauser);

        string memory evRoles = "AegoraEvidenceRegistry";
        vm.serializeAddress(evRoles, "EVIDENCE_ANCHOR_ROLE", r.evidenceAnchor);
        string memory evJson = vm.serializeAddress(evRoles, "PAUSER_ROLE", r.pauser);

        string memory escrowRoles = "AegoraEscrowHook";
        vm.serializeAddress(escrowRoles, "DISPUTE_RESOLVER_ROLE", r.disputeResolver);
        string memory escrowJson = vm.serializeAddress(escrowRoles, "PAUSER_ROLE", r.pauser);

        string memory tlRoles = "TimelockController";
        vm.serializeAddress(tlRoles, "PROPOSER_ROLE", r.admin);
        string memory tlJson = vm.serializeAddress(tlRoles, "EXECUTOR_ROLE", r.admin);

        string memory rolesJson = "rolesRoot";
        vm.serializeString(rolesJson, "AegoraRegistry", regJson);
        vm.serializeString(rolesJson, "AegoraPaymentManager", pmJson);
        vm.serializeString(rolesJson, "AegoraSpendVault", vaultJson);
        vm.serializeString(rolesJson, "AegoraEvidenceRegistry", evJson);
        vm.serializeString(rolesJson, "AegoraEscrowHook", escrowJson);
        string memory rolesFinal = vm.serializeString(rolesJson, "TimelockController", tlJson);

        string memory root = "root";
        vm.serializeUint(root, "schemaVersion", 2);
        vm.serializeUint(root, "chainId", block.chainid);
        vm.serializeString(root, "networkName", networkName);
        vm.serializeAddress(root, "deployer", deployer);
        vm.serializeAddress(root, "settlementAsset", settlementAsset);
        vm.serializeUint(root, "deployedAt", block.timestamp);
        // serializeString parses object-shaped JSON strings into nested objects (see Foundry serializeJson docs).
        vm.serializeString(root, "contracts", contractsJson);
        string memory finalJson = vm.serializeString(root, "roles", rolesFinal);

        path = string.concat("deployments/", networkName, "-", vm.toString(block.chainid), ".json");
        vm.writeJson(finalJson, path);
    }
}
