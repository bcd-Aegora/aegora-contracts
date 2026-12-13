// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ProtocolFixture} from "../helpers/ProtocolFixture.sol";
import {AegoraTestBase} from "../helpers/AegoraTestBase.sol";
import {AegoraRegistry} from "../../src/AegoraRegistry.sol";
import {AegoraEvidenceRegistry} from "../../src/AegoraEvidenceRegistry.sol";
import {AegoraPaymentManager} from "../../src/AegoraPaymentManager.sol";
import {AegoraSpendVault} from "../../src/AegoraSpendVault.sol";
import {AegoraEscrowHook} from "../../src/hooks/AegoraEscrowHook.sol";
import {Aegora7702Executor} from "../../src/accounts/Aegora7702Executor.sol";
import {AegoraPolicyModule} from "../../src/modules/AegoraPolicyModule.sol";
import {IAegoraRegistry} from "../../src/interfaces/IAegoraRegistry.sol";
import {IAegoraPaymentManager} from "../../src/interfaces/IAegoraPaymentManager.sol";
import {MockERC20} from "../../script/mocks/MockERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

/// @dev Rejected inputs and wrong-state calls on the registry, evidence, payment, vault and escrow contracts.
contract CoreFailurePathsTest is ProtocolFixture {
    bytes32 internal constant UNKNOWN = keccak256("unknown");
    address internal evaluator = makeAddr("evaluator");

    function setUp() public {
        _deployCore();
        usdc.mint(address(this), 10_000e6);
        usdc.approve(address(vault), type(uint256).max);
        vault.deposit(AGENT, address(usdc), 2_000e6);
    }

    // ------------------------------------------------------------ constructors

    function test_constructors_rejectZeroAddresses() public {
        vm.expectRevert(AegoraRegistry.ZeroAddress.selector);
        new AegoraRegistry(address(0));
        vm.expectRevert(AegoraEvidenceRegistry.ZeroAddress.selector);
        new AegoraEvidenceRegistry(address(0));
        vm.expectRevert(AegoraPaymentManager.ZeroAddress.selector);
        new AegoraPaymentManager(admin, address(0));
        vm.expectRevert(AegoraSpendVault.ZeroAddress.selector);
        new AegoraSpendVault(admin, address(registry), address(0));
        vm.expectRevert(AegoraEscrowHook.ZeroAddress.selector);
        new AegoraEscrowHook(admin, address(registry), address(0));
    }

    // ------------------------------------------------------------ evidence

    function test_evidence_rejectsEmptyInputs() public {
        vm.startPrank(evidenceAnchor);
        vm.expectRevert(AegoraEvidenceRegistry.ZeroId.selector);
        evidence.anchorReceipt(bytes32(0), UNKNOWN);
        vm.expectRevert(AegoraEvidenceRegistry.ZeroHash.selector);
        evidence.anchorReceipt(UNKNOWN, bytes32(0));
        vm.expectRevert(AegoraEvidenceRegistry.ZeroId.selector);
        evidence.anchorReceiptBatch(bytes32(0), WORKSPACE, UNKNOWN, 1, UNKNOWN);
        vm.expectRevert(AegoraEvidenceRegistry.ZeroHash.selector);
        evidence.anchorReceiptBatch(UNKNOWN, WORKSPACE, bytes32(0), 1, UNKNOWN);
        vm.expectRevert(AegoraEvidenceRegistry.ZeroLeafCount.selector);
        evidence.anchorReceiptBatch(UNKNOWN, WORKSPACE, UNKNOWN, 0, UNKNOWN);
        vm.stopPrank();
    }

    function test_evidence_batchIdCannotBeReused() public {
        vm.startPrank(evidenceAnchor);
        evidence.anchorReceiptBatch(UNKNOWN, WORKSPACE, UNKNOWN, 1, UNKNOWN);
        vm.expectRevert(abi.encodeWithSelector(AegoraEvidenceRegistry.BatchAlreadyAnchored.selector, UNKNOWN));
        evidence.anchorReceiptBatch(UNKNOWN, WORKSPACE, keccak256("other root"), 2, UNKNOWN);
        vm.stopPrank();
    }

    // ------------------------------------------------------------ registry

    function test_registry_rejectsZeroValues() public {
        vm.prank(admin);
        vm.expectRevert(AegoraRegistry.ZeroAddress.selector);
        registry.setHookAllowed(address(0), true);

        vm.startPrank(registrar);
        vm.expectRevert(AegoraRegistry.ZeroId.selector);
        registry.registerProvider(WORKSPACE, bytes32(0), payTo, UNKNOWN);
        vm.expectRevert(AegoraRegistry.ZeroPayTo.selector);
        registry.setProviderPayTo(WORKSPACE, PROVIDER, address(0));
        vm.expectRevert(AegoraRegistry.ZeroPolicyHash.selector);
        registry.anchorPolicy(AGENT, bytes32(0), 2, 0);
        vm.expectRevert(AegoraRegistry.ZeroId.selector);
        registry.setWorkspaceApprover(bytes32(0), stranger, true);
        vm.expectRevert(AegoraRegistry.ZeroId.selector);
        registry.setWorkspaceApprovalThreshold(bytes32(0), 1);
        vm.stopPrank();
    }

    function test_registry_rejectsUnknownRecords() public {
        bytes memory unknownAgent = abi.encodeWithSelector(AegoraRegistry.UnknownAgent.selector, UNKNOWN);
        bytes memory unknownProvider = abi.encodeWithSelector(AegoraRegistry.UnknownProvider.selector, UNKNOWN);
        bytes memory unknownPolicy = abi.encodeWithSelector(AegoraRegistry.UnknownPolicy.selector, UNKNOWN);

        vm.startPrank(registrar);
        vm.expectRevert(unknownAgent);
        registry.setAgentStatus(UNKNOWN, IAegoraRegistry.EntityStatus.Paused);
        vm.expectRevert(unknownAgent);
        registry.setAgentAssetLimits(UNKNOWN, address(usdc), 1, 1);
        vm.expectRevert(unknownAgent);
        registry.anchorPolicy(UNKNOWN, POLICY_HASH, 1, 0);
        vm.expectRevert(unknownProvider);
        registry.setProviderStatus(WORKSPACE, UNKNOWN, IAegoraRegistry.EntityStatus.Paused);
        vm.expectRevert(unknownProvider);
        registry.setProviderPayTo(WORKSPACE, UNKNOWN, payTo);
        vm.expectRevert(unknownPolicy);
        registry.setPolicyExpiry(UNKNOWN, 0);
        vm.expectRevert(unknownPolicy);
        registry.revokePolicy(UNKNOWN);
        vm.stopPrank();
    }

    function test_registry_revokedAgentIsFinal() public {
        bytes memory terminal = abi.encodeWithSelector(AegoraRegistry.AgentRevokedTerminal.selector, AGENT);
        vm.startPrank(registrar);
        registry.setAgentStatus(AGENT, IAegoraRegistry.EntityStatus.Revoked);
        vm.expectRevert(terminal);
        registry.setAgentAssetLimits(AGENT, address(usdc), 1, 1);
        vm.expectRevert(terminal);
        registry.anchorPolicy(AGENT, POLICY_HASH, 2, 0);
        vm.stopPrank();
    }

    function test_registry_revokedPolicyIsFinal() public {
        bytes memory revoked = abi.encodeWithSelector(AegoraRegistry.PolicyIsRevoked.selector, AGENT);
        vm.startPrank(registrar);
        registry.revokePolicy(AGENT);
        vm.expectRevert(revoked);
        registry.setPolicyExpiry(AGENT, 0);
        vm.expectRevert(revoked);
        registry.revokePolicy(AGENT);
        vm.stopPrank();
    }

    function test_registry_rejectsPastPolicyExpiry() public {
        uint64 past = uint64(block.timestamp);
        vm.prank(registrar);
        vm.expectRevert(abi.encodeWithSelector(AegoraRegistry.InvalidPolicyExpiry.selector, past));
        registry.setPolicyExpiry(AGENT, past);
    }

    function test_registry_providerStatusRules() public {
        vm.startPrank(registrar);
        vm.expectRevert(abi.encodeWithSelector(AegoraRegistry.ProviderAlreadyRegistered.selector, PROVIDER));
        registry.registerProvider(WORKSPACE, PROVIDER, payTo, UNKNOWN);
        vm.expectRevert(
            abi.encodeWithSelector(
                AegoraRegistry.InvalidStatusTransition.selector,
                IAegoraRegistry.EntityStatus.Active,
                IAegoraRegistry.EntityStatus.Active
            )
        );
        registry.setProviderStatus(WORKSPACE, PROVIDER, IAegoraRegistry.EntityStatus.Active);
        registry.setProviderStatus(WORKSPACE, PROVIDER, IAegoraRegistry.EntityStatus.Revoked);
        vm.expectRevert(abi.encodeWithSelector(AegoraRegistry.ProviderRevokedTerminal.selector, PROVIDER));
        registry.setProviderStatus(WORKSPACE, PROVIDER, IAegoraRegistry.EntityStatus.Active);
        vm.stopPrank();
    }

    function test_registry_pauseBlocksEverythingExceptRevocation() public {
        vm.prank(pauser);
        registry.pause();

        vm.startPrank(registrar);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        registry.setAgentStatus(AGENT, IAegoraRegistry.EntityStatus.Paused);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        registry.setProviderStatus(WORKSPACE, PROVIDER, IAegoraRegistry.EntityStatus.Paused);
        registry.setAgentStatus(AGENT, IAegoraRegistry.EntityStatus.Revoked);
        registry.setProviderStatus(WORKSPACE, PROVIDER, IAegoraRegistry.EntityStatus.Revoked);
        vm.stopPrank();
    }

    // ------------------------------------------------------------ payment manager

    function _expectAuthorizeRevert(IAegoraPaymentManager.AuthorizationParams memory p, bytes4 selector) internal {
        bytes[] memory none = new bytes[](0);
        vm.prank(authorizer);
        vm.expectPartialRevert(selector);
        pm.authorize(p, none);
    }

    function _valid() internal view returns (IAegoraPaymentManager.AuthorizationParams memory) {
        return _params(UNKNOWN, address(usdc), 10e6, address(0), bytes32(0));
    }

    function test_authorize_rejectsEmptyFields() public {
        IAegoraPaymentManager.AuthorizationParams memory p = _valid();
        p.paymentId = bytes32(0);
        _expectAuthorizeRevert(p, AegoraPaymentManager.ZeroId.selector);

        p = _valid();
        p.policyHash = bytes32(0);
        _expectAuthorizeRevert(p, AegoraPaymentManager.ZeroId.selector);

        p = _valid();
        p.payTo = address(0);
        _expectAuthorizeRevert(p, AegoraPaymentManager.ZeroAddress.selector);

        p = _valid();
        p.amountBaseUnits = 0;
        _expectAuthorizeRevert(p, AegoraPaymentManager.ZeroAmount.selector);
    }

    function test_authorize_rejectsAgentFromAnotherWorkspace() public {
        IAegoraPaymentManager.AuthorizationParams memory p = _valid();
        p.workspaceId = OTHER_WORKSPACE;
        _expectAuthorizeRevert(p, AegoraPaymentManager.WorkspaceMismatch.selector);
    }

    function test_authorize_rejectsExpiredPolicy() public {
        vm.prank(registrar);
        registry.setPolicyExpiry(AGENT, uint64(block.timestamp + 1 hours));
        vm.warp(block.timestamp + 2 hours);
        _expectAuthorizeRevert(_valid(), AegoraPaymentManager.PolicyNotLive.selector);
    }

    function test_authorize_rejectsAssetWithoutLimit() public {
        MockERC20 dai = new MockERC20("Mock DAI", "mDAI", 18);
        vm.prank(admin);
        registry.setAssetAllowed(address(dai), true);
        IAegoraPaymentManager.AuthorizationParams memory p = _valid();
        p.asset = address(dai);
        _expectAuthorizeRevert(p, AegoraPaymentManager.LimitNotConfigured.selector);
    }

    function test_authorize_needsAnApprovalThreshold() public {
        bytes32 agent = keccak256("agent:globex");
        vm.startPrank(registrar);
        registry.registerAgent(OTHER_WORKSPACE, agent, UNKNOWN);
        registry.setAgentAssetLimits(agent, address(usdc), HARD_LIMIT, AUTONOMOUS_LIMIT);
        registry.registerProvider(OTHER_WORKSPACE, PROVIDER, payTo, UNKNOWN);
        registry.anchorPolicy(agent, POLICY_HASH, 1, 0);
        vm.stopPrank();

        IAegoraPaymentManager.AuthorizationParams memory p =
            _paramsForAgent(agent, UNKNOWN, address(usdc), 10e6, address(0), bytes32(0));
        p.workspaceId = OTHER_WORKSPACE;
        p.requiresApproval = true;

        _expectAuthorizeRevert(p, AegoraPaymentManager.ApprovalPolicyMissing.selector);
        vm.prank(authorizer);
        vm.expectPartialRevert(AegoraPaymentManager.ApprovalPolicyMissing.selector);
        pm.authorizeWithApprovers(p, new address[](0), new bytes[](0));
    }

    function test_authorize_rejectsTooManySignatures() public {
        IAegoraPaymentManager.AuthorizationParams memory p = _valid();
        p.requiresApproval = true;
        uint256 n = pm.MAX_APPROVERS() + 1;

        vm.startPrank(authorizer);
        vm.expectRevert(AegoraPaymentManager.TooManyApprovals.selector);
        pm.authorize(p, new bytes[](n));
        vm.expectRevert(AegoraPaymentManager.TooManyApprovals.selector);
        pm.authorizeWithApprovers(p, new address[](n), new bytes[](n));
        vm.stopPrank();
    }

    function test_revoke_needsALiveAuthorization() public {
        vm.prank(authorizer);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.NotAuthorized.selector, UNKNOWN));
        pm.revoke(UNKNOWN);
    }

    function test_isReadyForSettlement_falseForChangedTermsOrPausedProvider() public {
        _authorizeAutonomous(UNKNOWN, address(usdc), 10e6, address(0), bytes32(0));
        assertTrue(pm.isReadyForSettlement(UNKNOWN, AGENT, payTo, address(usdc), 10e6, address(0), bytes32(0)));
        assertFalse(pm.isReadyForSettlement(UNKNOWN, AGENT, payTo, address(usdc), 11e6, address(0), bytes32(0)));

        vm.prank(registrar);
        registry.setProviderStatus(WORKSPACE, PROVIDER, IAegoraRegistry.EntityStatus.Paused);
        assertFalse(pm.isReadyForSettlement(UNKNOWN, AGENT, payTo, address(usdc), 10e6, address(0), bytes32(0)));
    }

    // ------------------------------------------------------------ vault

    function test_vault_rejectsBadAmountsAndAssets() public {
        vm.startPrank(fundManager);
        vm.expectRevert(AegoraSpendVault.ZeroAmount.selector);
        vault.withdraw(AGENT, address(usdc), stranger, 0);
        vm.expectRevert(abi.encodeWithSelector(AegoraSpendVault.AssetNotAllowed.selector, stranger));
        vault.setDailyLimit(AGENT, stranger, 1);
        vm.stopPrank();

        vm.startPrank(executor);
        vm.expectRevert(AegoraSpendVault.ZeroAmount.selector);
        vault.executePayment(UNKNOWN, AGENT, address(usdc), payTo, 0, address(0), "");
        vm.expectRevert(
            abi.encodeWithSelector(
                AegoraSpendVault.InsufficientBalance.selector, AGENT, address(usdc), 3_000e6, 2_000e6
            )
        );
        vault.executePayment(UNKNOWN, AGENT, address(usdc), payTo, 3_000e6, address(0), "");
        vm.stopPrank();
    }

    // ------------------------------------------------------------ escrow

    function _fundEscrow(bytes32 id) internal {
        bytes memory data = abi.encode(evaluator, uint64(block.timestamp + 3 days), keccak256("terms"));
        _authorizeApprovedFull(id, 200e6, address(escrow), keccak256(data));
        vm.prank(executor);
        vault.executePayment(id, AGENT, address(usdc), payTo, 200e6, address(escrow), data);
    }

    function test_escrow_rejectsSecondFundingForOnePayment() public {
        _fundEscrow(UNKNOWN);
        vm.prank(address(vault));
        vm.expectRevert(abi.encodeWithSelector(AegoraEscrowHook.EscrowAlreadyExists.selector, UNKNOWN));
        escrow.onSettled(UNKNOWN, WORKSPACE, AGENT, payTo, address(usdc), 1, "");
    }

    function test_escrow_rejectsLateDelivery() public {
        _fundEscrow(UNKNOWN);
        vm.warp(block.timestamp + 4 days);
        vm.prank(payTo);
        vm.expectRevert(abi.encodeWithSelector(AegoraEscrowHook.DeadlinePassed.selector, UNKNOWN));
        escrow.submitDeliverable(UNKNOWN, UNKNOWN);
    }

    function test_escrow_strangerCannotDispute() public {
        _fundEscrow(UNKNOWN);
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(AegoraEscrowHook.NotDisputer.selector, stranger));
        escrow.dispute(UNKNOWN, UNKNOWN);
    }

    function test_escrow_releasedEscrowCannotChange() public {
        _fundEscrow(UNKNOWN);
        vm.prank(evaluator);
        escrow.release(UNKNOWN);

        vm.prank(payTo);
        vm.expectPartialRevert(AegoraEscrowHook.InvalidState.selector);
        escrow.submitDeliverable(UNKNOWN, UNKNOWN);
        vm.prank(evaluator);
        vm.expectPartialRevert(AegoraEscrowHook.InvalidState.selector);
        escrow.dispute(UNKNOWN, UNKNOWN);
        vm.prank(disputeResolver);
        vm.expectPartialRevert(AegoraEscrowHook.InvalidState.selector);
        escrow.resolveDispute(UNKNOWN, true);
    }

    function test_escrow_unknownPaymentCannotBeRefunded() public {
        vm.expectRevert(abi.encodeWithSelector(AegoraEscrowHook.UnknownEscrow.selector, UNKNOWN));
        escrow.refundExpired(UNKNOWN);
    }

    function test_escrow_disputeRefundsOnlyAfterTimeout() public {
        _fundEscrow(UNKNOWN);
        vm.prank(evaluator);
        escrow.dispute(UNKNOWN, UNKNOWN);
        uint256 before = vault.balanceOf(AGENT, address(usdc));

        vm.expectRevert(abi.encodeWithSelector(AegoraEscrowHook.DeadlineNotPassed.selector, UNKNOWN));
        escrow.refundExpired(UNKNOWN);

        vm.warp(block.timestamp + escrow.DISPUTE_TIMEOUT() + 1);
        escrow.refundExpired(UNKNOWN);
        assertEq(vault.balanceOf(AGENT, address(usdc)), before + 200e6);
    }
}

/// @dev Rejected session key settings and malformed session calls.
contract ExecutorFailurePathsTest is AegoraTestBase {
    Aegora7702Executor internal account;
    AegoraRegistry internal registry;
    MockERC20 internal usdc;
    address internal owner = makeAddr("owner");
    address internal sessionKey = makeAddr("sessionKey");

    function setUp() public {
        vm.etch(owner, address(new Aegora7702Executor()).code);
        account = Aegora7702Executor(payable(owner));
        registry = new AegoraRegistry(admin);
        usdc = new MockERC20("Mock USDC", "mUSDC", 6);
        vm.startPrank(admin);
        registry.grantRole(registry.REGISTRAR_ROLE(), registrar);
        vm.stopPrank();
        vm.startPrank(registrar);
        registry.registerAgent(WORKSPACE, AGENT, keccak256("meta"));
        registry.anchorPolicy(AGENT, POLICY_HASH, 1, 0);
        vm.stopPrank();
    }

    function _config(bytes4 selector) internal view returns (Aegora7702Executor.SessionKeyConfig memory) {
        return Aegora7702Executor.SessionKeyConfig({
            agentId: AGENT,
            registry: address(registry),
            target: address(usdc),
            selector: selector,
            allowedRecipient: payTo,
            maxNativeValuePerCall: 0,
            maxCumulativeNativeValue: 0,
            maxTokenAmountPerCall: 100e6,
            maxCumulativeTokenAmount: 250e6,
            validAfter: uint64(block.timestamp),
            validUntil: uint64(block.timestamp + 1 days)
        });
    }

    function test_setSessionKey_rejectsZeroTargetAndEmptyWindow() public {
        Aegora7702Executor.SessionKeyConfig memory c = _config(IERC20.transfer.selector);
        c.target = address(0);
        vm.prank(owner);
        vm.expectRevert(Aegora7702Executor.ZeroAddress.selector);
        account.setSessionKey(sessionKey, c);

        c = _config(IERC20.transfer.selector);
        c.validUntil = c.validAfter;
        vm.prank(owner);
        vm.expectRevert(Aegora7702Executor.InvalidWindow.selector);
        account.setSessionKey(sessionKey, c);
    }

    function test_sessionCall_rejectsTruncatedData() public {
        vm.prank(owner);
        account.setSessionKey(sessionKey, _config(IERC20.transfer.selector));

        vm.prank(sessionKey);
        vm.expectRevert(abi.encodeWithSelector(Aegora7702Executor.SelectorNotAllowed.selector, bytes4(0)));
        account.execute(address(usdc), 0, hex"a905");

        vm.prank(sessionKey);
        vm.expectRevert(Aegora7702Executor.MalformedTokenCall.selector);
        account.execute(address(usdc), 0, abi.encodeWithSelector(IERC20.transfer.selector, payTo));
    }
}

/// @dev Rejected installs and executions on the ERC-7579 policy module. This test contract plays the account.
contract PolicyModuleFailurePathsTest is AegoraTestBase {
    AegoraRegistry internal registry;
    AegoraPolicyModule internal module;
    MockERC20 internal usdc;
    address internal vault = makeAddr("vault");

    function setUp() public {
        registry = new AegoraRegistry(admin);
        module = new AegoraPolicyModule();
        usdc = new MockERC20("Mock USDC", "mUSDC", 6);
        vm.startPrank(admin);
        registry.grantRole(registry.REGISTRAR_ROLE(), registrar);
        vm.stopPrank();
        vm.startPrank(registrar);
        registry.registerAgent(WORKSPACE, AGENT, keccak256("meta"));
        registry.anchorPolicy(AGENT, POLICY_HASH, 1, 0);
        vm.stopPrank();
    }

    function _install() internal {
        module.onInstall(abi.encode(AGENT, address(registry), vault, false));
    }

    function _preCheck(bytes memory exec) internal {
        module.preCheck(address(this), 0, abi.encodeWithSignature("execute(bytes32,bytes)", bytes32(0), exec));
    }

    function _call(address target, bytes memory data) internal pure returns (bytes memory) {
        return abi.encodePacked(target, uint256(0), data);
    }

    function test_onInstall_rejectsBadConfig() public {
        vm.expectRevert(AegoraPolicyModule.InvalidConfig.selector);
        module.onInstall(abi.encode(bytes32(0), address(registry), vault, false));

        bytes32 unknown = keccak256("unknown");
        vm.expectRevert(abi.encodeWithSelector(AegoraPolicyModule.UnknownAgent.selector, unknown));
        module.onInstall(abi.encode(unknown, address(registry), vault, false));
    }

    function test_callsNeedAnInstalledModule() public {
        bytes memory notInstalled = abi.encodeWithSelector(AegoraPolicyModule.NotInitialized.selector, address(this));
        vm.expectRevert(notInstalled);
        module.onUninstall("");
        vm.expectRevert(notInstalled);
        module.setDailyLimit(address(usdc), 1);
        vm.expectRevert(notInstalled);
        _preCheck("");
    }

    function test_preCheck_rejectsMalformedExecution() public {
        _install();
        vm.expectRevert(AegoraPolicyModule.MalformedExecution.selector);
        _preCheck(hex"1234");
        vm.expectRevert(AegoraPolicyModule.MalformedExecution.selector);
        _preCheck(_call(address(usdc), hex"12"));
    }

    function test_preCheck_rejectsUnlistedAsset() public {
        _install();
        bytes memory notAllowed = abi.encodeWithSelector(AegoraPolicyModule.AssetNotAllowed.selector, address(usdc));

        vm.expectRevert(notAllowed);
        _preCheck(_call(address(usdc), abi.encodeCall(IERC20.transfer, (payTo, 1))));
        vm.expectRevert(notAllowed);
        _preCheck(_call(vault, abi.encodeCall(AegoraSpendVault.deposit, (AGENT, address(usdc), 1))));
    }

    function test_preCheck_rejectsAssetWithoutLimit() public {
        _install();
        vm.prank(admin);
        registry.setAssetAllowed(address(usdc), true);
        vm.expectRevert(AegoraPolicyModule.LimitNotConfigured.selector);
        _preCheck(_call(address(usdc), abi.encodeCall(IERC20.transfer, (payTo, 1))));
    }
}
