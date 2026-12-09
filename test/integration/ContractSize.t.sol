// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {AegoraRegistry} from "../../src/AegoraRegistry.sol";
import {AegoraEvidenceRegistry} from "../../src/AegoraEvidenceRegistry.sol";
import {AegoraPaymentManager} from "../../src/AegoraPaymentManager.sol";
import {AegoraSpendVault} from "../../src/AegoraSpendVault.sol";
import {AegoraEscrowHook} from "../../src/hooks/AegoraEscrowHook.sol";
import {Aegora7702Executor} from "../../src/accounts/Aegora7702Executor.sol";
import {AegoraPolicyModule} from "../../src/modules/AegoraPolicyModule.sol";

/// @dev EIP-170: runtime bytecode must stay under 24,576 bytes.
contract ContractSizeTest is Test {
    uint256 internal constant EIP170_LIMIT = 24_576;

    function test_registrySize() public pure {
        assertLe(type(AegoraRegistry).runtimeCode.length, EIP170_LIMIT);
    }

    function test_evidenceRegistrySize() public pure {
        assertLe(type(AegoraEvidenceRegistry).runtimeCode.length, EIP170_LIMIT);
    }

    function test_paymentManagerSize() public {
        address registry = address(new AegoraRegistry(address(this)));
        AegoraPaymentManager pm = new AegoraPaymentManager(address(this), registry);
        assertLe(address(pm).code.length, EIP170_LIMIT);
    }

    function test_spendVaultSize() public {
        address registry = address(new AegoraRegistry(address(this)));
        AegoraPaymentManager pm = new AegoraPaymentManager(address(this), registry);
        AegoraSpendVault vault = new AegoraSpendVault(address(this), registry, address(pm));
        assertLe(address(vault).code.length, EIP170_LIMIT);
    }

    function test_escrowHookSize() public {
        address registry = address(new AegoraRegistry(address(this)));
        AegoraPaymentManager pm = new AegoraPaymentManager(address(this), registry);
        AegoraSpendVault vault = new AegoraSpendVault(address(this), registry, address(pm));
        AegoraEscrowHook hook = new AegoraEscrowHook(address(this), registry, address(vault));
        assertLe(address(hook).code.length, EIP170_LIMIT);
    }

    function test_executorSize() public pure {
        assertLe(type(Aegora7702Executor).runtimeCode.length, EIP170_LIMIT);
    }

    function test_policyModuleSize() public pure {
        assertLe(type(AegoraPolicyModule).runtimeCode.length, EIP170_LIMIT);
    }
}
