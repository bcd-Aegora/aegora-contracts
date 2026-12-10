// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {stdJson} from "forge-std/StdJson.sol";
import {AegoraRegistry} from "../src/AegoraRegistry.sol";
import {AegoraEvidenceRegistry} from "../src/AegoraEvidenceRegistry.sol";
import {AegoraPaymentManager} from "../src/AegoraPaymentManager.sol";
import {AegoraSpendVault} from "../src/AegoraSpendVault.sol";
import {AegoraEscrowHook} from "../src/hooks/AegoraEscrowHook.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";

/// @notice Checks live chain state against a manifest. Callable from tests and from `forge script` on-chain.
contract VerifyDeployment is Script {
    using stdJson for string;

    function run() external view {
        string[] memory failures = verify(vm.envString("MANIFEST_PATH"));
        for (uint256 i; i < failures.length; ++i) {
            console2.log(failures[i]);
        }
        require(failures.length == 0, "VerifyDeployment: failures found");
    }

    function verify(string memory path) public view returns (string[] memory failures) {
        string memory json = vm.readFile(path);
        failures = new string[](64);
        uint256 n = _verifyCode(json, failures);
        n = _verifyWiring(json, failures, n);
        n = _verifyRoles(json, failures, n);
        n = _verifyTimelockAdmin(json, failures, n);
        n = _verifyDeployer(json, failures, n);
        n = _verifyAllowlist(json, failures, n);
        assembly ("memory-safe") {
            mstore(failures, n)
        }
    }

    function _verifyCode(string memory json, string[] memory failures) internal view returns (uint256 n) {
        address registryAddr = json.readAddress(".contracts.AegoraRegistry");
        address evidenceAddr = json.readAddress(".contracts.AegoraEvidenceRegistry");
        address pmAddr = json.readAddress(".contracts.AegoraPaymentManager");
        address vaultAddr = json.readAddress(".contracts.AegoraSpendVault");
        address escrowAddr = json.readAddress(".contracts.AegoraEscrowHook");
        address timelockAddr = json.readAddress(".contracts.TimelockController");

        address[6] memory addrs = [registryAddr, evidenceAddr, pmAddr, vaultAddr, escrowAddr, timelockAddr];
        for (uint256 i; i < addrs.length; ++i) {
            if (addrs[i].code.length == 0) failures[n++] = string.concat("no code at ", vm.toString(addrs[i]));
        }
    }

    function _verifyWiring(string memory json, string[] memory failures, uint256 n) internal view returns (uint256) {
        address registryAddr = json.readAddress(".contracts.AegoraRegistry");
        address pmAddr = json.readAddress(".contracts.AegoraPaymentManager");
        address vaultAddr = json.readAddress(".contracts.AegoraSpendVault");
        address escrowAddr = json.readAddress(".contracts.AegoraEscrowHook");

        AegoraPaymentManager pm = AegoraPaymentManager(pmAddr);
        AegoraSpendVault vault = AegoraSpendVault(vaultAddr);
        AegoraEscrowHook escrow = AegoraEscrowHook(escrowAddr);
        if (address(pm.registry()) != registryAddr) failures[n++] = "PaymentManager.registry mismatch";
        if (address(vault.registry()) != registryAddr) failures[n++] = "SpendVault.registry mismatch";
        if (address(vault.paymentManager()) != pmAddr) failures[n++] = "SpendVault.paymentManager mismatch";
        if (address(escrow.registry()) != registryAddr) failures[n++] = "EscrowHook.registry mismatch";
        if (escrow.vault() != vaultAddr) failures[n++] = "EscrowHook.vault mismatch";
        return n;
    }

    function _verifyRoles(string memory json, string[] memory failures, uint256 n) internal view returns (uint256) {
        address registryAddr = json.readAddress(".contracts.AegoraRegistry");
        address pmAddr = json.readAddress(".contracts.AegoraPaymentManager");
        address vaultAddr = json.readAddress(".contracts.AegoraSpendVault");

        AegoraRegistry registry = AegoraRegistry(registryAddr);
        AegoraPaymentManager pm = AegoraPaymentManager(pmAddr);
        AegoraSpendVault vault = AegoraSpendVault(vaultAddr);

        bytes32 registrar = registry.REGISTRAR_ROLE();
        bytes32 settler = pm.SETTLER_ROLE();
        bytes32 executorRole = vault.EXECUTOR_ROLE();
        bytes32 fundManager = vault.FUND_MANAGER_ROLE();

        address registrarHolder = json.readAddress(".roles.AegoraRegistry.REGISTRAR_ROLE");
        address authorizerHolder = json.readAddress(".roles.AegoraPaymentManager.AUTHORIZER_ROLE");
        if (registrarHolder == authorizerHolder) failures[n++] = "REGISTRAR and AUTHORIZER share an address";

        if (registry.hasRole(registrar, authorizerHolder)) {
            failures[n++] = "AUTHORIZER holds REGISTRAR_ROLE on Registry";
        }
        if (pm.hasRole(settler, authorizerHolder)) failures[n++] = "AUTHORIZER holds SETTLER_ROLE on PaymentManager";
        if (!pm.hasRole(settler, vaultAddr)) failures[n++] = "SpendVault is not SETTLER on PaymentManager";

        address executorHolder = json.readAddress(".roles.AegoraSpendVault.EXECUTOR_ROLE");
        if (!vault.hasRole(executorRole, executorHolder)) failures[n++] = "EXECUTOR role missing on SpendVault";
        if (vault.hasRole(fundManager, executorHolder)) failures[n++] = "EXECUTOR holds FUND_MANAGER on SpendVault";

        address evidenceAnchor = json.readAddress(".roles.AegoraEvidenceRegistry.EVIDENCE_ANCHOR_ROLE");
        address fundManagerHolder = json.readAddress(".roles.AegoraSpendVault.FUND_MANAGER_ROLE");
        address pauser = json.readAddress(".roles.AegoraRegistry.PAUSER_ROLE");

        address[6] memory ops =
            [registrarHolder, authorizerHolder, executorHolder, evidenceAnchor, fundManagerHolder, pauser];
        for (uint256 i; i < ops.length; ++i) {
            for (uint256 j = i + 1; j < ops.length; ++j) {
                if (ops[i] == ops[j]) {
                    failures[n++] = string.concat(
                        "operational roles share an address: indexes ", vm.toString(i), " and ", vm.toString(j)
                    );
                }
            }
        }
        return n;
    }

    /// @dev The admin hand-off must end with the TimelockController holding DEFAULT_ADMIN_ROLE on every core contract.
    ///      Without this check a broken hand-off would pass verification while the deployer's admin is already gone.
    function _verifyTimelockAdmin(string memory json, string[] memory failures, uint256 n)
        internal
        view
        returns (uint256)
    {
        address timelockAddr = json.readAddress(".contracts.TimelockController");
        address[5] memory cores = [
            json.readAddress(".contracts.AegoraRegistry"),
            json.readAddress(".contracts.AegoraEvidenceRegistry"),
            json.readAddress(".contracts.AegoraPaymentManager"),
            json.readAddress(".contracts.AegoraSpendVault"),
            json.readAddress(".contracts.AegoraEscrowHook")
        ];
        string[5] memory names = [
            "AegoraRegistry", "AegoraEvidenceRegistry", "AegoraPaymentManager", "AegoraSpendVault", "AegoraEscrowHook"
        ];
        for (uint256 i; i < cores.length; ++i) {
            if (!IAccessControl(cores[i]).hasRole(bytes32(0), timelockAddr)) {
                failures[n++] = string.concat("TimelockController lacks DEFAULT_ADMIN_ROLE on ", names[i]);
            }
        }
        TimelockController tl = TimelockController(payable(timelockAddr));
        uint256 expectedDelay = block.chainid == 31337 ? 0 : 2 days;
        if (tl.getMinDelay() != expectedDelay) {
            failures[n++] = "TimelockController minDelay mismatch";
        }
        address proposer = json.readAddress(".roles.TimelockController.PROPOSER_ROLE");
        address executor = json.readAddress(".roles.TimelockController.EXECUTOR_ROLE");
        if (!tl.hasRole(tl.PROPOSER_ROLE(), proposer)) {
            failures[n++] = "TimelockController proposer missing PROPOSER_ROLE";
        }
        if (!tl.hasRole(tl.EXECUTOR_ROLE(), executor)) {
            failures[n++] = "TimelockController executor missing EXECUTOR_ROLE";
        }
        return n;
    }

    function _verifyDeployer(string memory json, string[] memory failures, uint256 n) internal view returns (uint256) {
        address registryAddr = json.readAddress(".contracts.AegoraRegistry");
        address evidenceAddr = json.readAddress(".contracts.AegoraEvidenceRegistry");
        address pmAddr = json.readAddress(".contracts.AegoraPaymentManager");
        address vaultAddr = json.readAddress(".contracts.AegoraSpendVault");
        address escrowAddr = json.readAddress(".contracts.AegoraEscrowHook");

        address deployer = json.readAddress(".deployer");
        address admin = json.readAddress(".roles.AegoraRegistry.DEFAULT_ADMIN_ROLE");
        if (deployer == admin) return n;

        AegoraRegistry registry = AegoraRegistry(registryAddr);
        AegoraPaymentManager pm = AegoraPaymentManager(pmAddr);
        AegoraSpendVault vault = AegoraSpendVault(vaultAddr);
        AegoraEvidenceRegistry evidence = AegoraEvidenceRegistry(evidenceAddr);
        AegoraEscrowHook escrow = AegoraEscrowHook(escrowAddr);

        bytes32 registrar = registry.REGISTRAR_ROLE();
        bytes32 authorizer = pm.AUTHORIZER_ROLE();
        bytes32 settler = pm.SETTLER_ROLE();
        bytes32 executorRole = vault.EXECUTOR_ROLE();
        bytes32 fundManager = vault.FUND_MANAGER_ROLE();

        bool stillHolds = registry.hasRole(bytes32(0), deployer) || registry.hasRole(registrar, deployer)
            || registry.hasRole(registry.PAUSER_ROLE(), deployer) || pm.hasRole(bytes32(0), deployer)
            || pm.hasRole(authorizer, deployer) || pm.hasRole(settler, deployer) || vault.hasRole(bytes32(0), deployer)
            || vault.hasRole(executorRole, deployer) || vault.hasRole(fundManager, deployer)
            || evidence.hasRole(bytes32(0), deployer) || escrow.hasRole(bytes32(0), deployer);
        if (stillHolds) failures[n++] = "deployer still holds an admin or operational role";
        return n;
    }

    function _verifyAllowlist(string memory json, string[] memory failures, uint256 n) internal view returns (uint256) {
        address registryAddr = json.readAddress(".contracts.AegoraRegistry");
        address escrowAddr = json.readAddress(".contracts.AegoraEscrowHook");
        AegoraRegistry registry = AegoraRegistry(registryAddr);
        if (!registry.isHookAllowed(escrowAddr)) failures[n++] = "EscrowHook not allowlisted";
        return n;
    }
}
