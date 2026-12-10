// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AegoraTestBase} from "../helpers/AegoraTestBase.sol";
import {AegoraRegistry} from "../../src/AegoraRegistry.sol";
import {AegoraPaymentManager} from "../../src/AegoraPaymentManager.sol";
import {IAegoraRegistry} from "../../src/interfaces/IAegoraRegistry.sol";
import {IAegoraPaymentManager} from "../../src/interfaces/IAegoraPaymentManager.sol";
import {MockERC20} from "../../script/mocks/MockERC20.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {MockERC1271Wallet} from "../mocks/MockERC1271Wallet.sol";

contract AegoraPaymentManagerTest is AegoraTestBase {
    AegoraRegistry internal registry;
    AegoraPaymentManager internal pm;
    MockERC20 internal usdc;

    uint256 internal constant HARD = 1_000e6;
    uint256 internal constant AUTONOMOUS = 100e6;
    bytes32 internal constant PAY_1 = keccak256("pay:1");

    function setUp() public {
        registry = new AegoraRegistry(admin);
        pm = new AegoraPaymentManager(admin, address(registry));
        usdc = new MockERC20("Mock USDC", "mUSDC", 6);

        vm.startPrank(admin);
        registry.grantRole(registry.REGISTRAR_ROLE(), registrar);
        registry.grantRole(registry.PAUSER_ROLE(), pauser);
        pm.grantRole(pm.AUTHORIZER_ROLE(), authorizer);
        pm.grantRole(pm.SETTLER_ROLE(), settler);
        pm.grantRole(pm.PAUSER_ROLE(), pauser);
        registry.setAssetAllowed(address(usdc), true);
        vm.stopPrank();

        vm.startPrank(registrar);
        registry.registerAgent(WORKSPACE, AGENT, keccak256("meta"));
        registry.setAgentAssetLimits(AGENT, address(usdc), HARD, AUTONOMOUS);
        registry.registerProvider(WORKSPACE, PROVIDER, payTo, keccak256("provider"));
        registry.anchorPolicy(AGENT, POLICY_HASH, 1, 0);
        registry.setWorkspaceApprover(WORKSPACE, vm.addr(APPROVER_A_KEY), true);
        registry.setWorkspaceApprover(WORKSPACE, vm.addr(APPROVER_B_KEY), true);
        registry.setWorkspaceApprover(WORKSPACE, vm.addr(APPROVER_C_KEY), true);
        registry.setWorkspaceApprovalThreshold(WORKSPACE, 2);
        vm.stopPrank();
    }

    function _params(bytes32 id, uint256 amount, bool requiresApproval)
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
            asset: address(usdc),
            amountBaseUnits: amount,
            policyHash: POLICY_HASH,
            policyVersion: 1,
            requestFingerprint: keccak256("request"),
            approvalRef: keccak256("approval-ref"),
            hook: address(0),
            hookDataHash: bytes32(0),
            expiresAt: uint64(block.timestamp + 1 days),
            requiresApproval: requiresApproval
        });
    }

    // ------------------------------------------------------------ autonomous path

    function test_authorize_autonomousPaymentNeedsNoApprovals() public {
        bytes[] memory none = new bytes[](0);
        vm.prank(authorizer);
        pm.authorize(_params(PAY_1, AUTONOMOUS, false), none);
        IAegoraPaymentManager.Authorization memory a = pm.getAuthorization(PAY_1);
        assertEq(uint8(a.status), uint8(IAegoraPaymentManager.AuthStatus.Authorized));
        assertEq(a.approverCount, 0);
        assertEq(a.chainId, block.chainid);
    }

    function test_authorize_unexpectedApprovalsRevertWhenNotRequired() public {
        IAegoraPaymentManager.AuthorizationParams memory p = _params(PAY_1, AUTONOMOUS, false);
        bytes[] memory sigs = new bytes[](1);
        sigs[0] = hex"00";
        vm.prank(authorizer);
        vm.expectRevert(AegoraPaymentManager.UnexpectedApprovals.selector);
        pm.authorize(p, sigs);
    }

    function test_authorize_rejectsReusedPaymentId() public {
        bytes[] memory none = new bytes[](0);
        vm.startPrank(authorizer);
        pm.authorize(_params(PAY_1, 1e6, false), none);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.PaymentIdAlreadyUsed.selector, PAY_1));
        pm.authorize(_params(PAY_1, 1e6, false), none);
        vm.stopPrank();
    }

    function test_authorize_rejectsPayToMismatch() public {
        IAegoraPaymentManager.AuthorizationParams memory p = _params(PAY_1, 1e6, false);
        p.payTo = stranger;
        bytes[] memory none = new bytes[](0);
        vm.prank(authorizer);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.PayToMismatch.selector, PROVIDER));
        pm.authorize(p, none);
    }

    function test_authorize_rejectsAboveHardLimit() public {
        IAegoraPaymentManager.AuthorizationParams memory p = _params(PAY_1, HARD + 1, true);
        bytes[] memory none = new bytes[](0);
        vm.prank(authorizer);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.HardLimitExceeded.selector, HARD + 1, HARD));
        pm.authorize(p, none);
    }

    // ------------------------------------------------------------ EIP-712 approvals

    function test_authorize_aboveAutonomousWithoutApprovalsReverts() public {
        bytes[] memory none = new bytes[](0);
        vm.prank(authorizer);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.ApprovalsRequired.selector, 2, 0));
        pm.authorize(_params(PAY_1, AUTONOMOUS + 1, false), none);
    }

    function test_authorize_oneOfOneApprovalWhenThresholdIsOne() public {
        vm.prank(registrar);
        registry.setWorkspaceApprovalThreshold(WORKSPACE, 1);

        IAegoraPaymentManager.AuthorizationParams memory p = _params(PAY_1, AUTONOMOUS + 1, false);
        uint256[] memory keys = new uint256[](1);
        keys[0] = APPROVER_A_KEY;
        bytes[] memory sigs = _sortedApprovals(keys, pm.hashPaymentApproval(p));
        vm.prank(authorizer);
        pm.authorize(p, sigs);
        assertEq(pm.getAuthorization(PAY_1).approverCount, 1);
    }

    function test_authorize_twoOfThreeApprovalsSucceed() public {
        IAegoraPaymentManager.AuthorizationParams memory p = _params(PAY_1, AUTONOMOUS + 1, false);
        uint256[] memory keys = new uint256[](2);
        keys[0] = APPROVER_A_KEY;
        keys[1] = APPROVER_C_KEY;
        bytes[] memory sigs = _sortedApprovals(keys, pm.hashPaymentApproval(p));
        vm.prank(authorizer);
        pm.authorize(p, sigs);
        assertEq(pm.getAuthorization(PAY_1).approverCount, 2);
    }

    function test_authorize_outOfOrderSignaturesRevert() public {
        IAegoraPaymentManager.AuthorizationParams memory p = _params(PAY_1, AUTONOMOUS + 1, false);
        uint256[] memory keys = new uint256[](2);
        keys[0] = APPROVER_A_KEY;
        keys[1] = APPROVER_B_KEY;
        bytes[] memory sigs = _sortedApprovals(keys, pm.hashPaymentApproval(p));
        address addrA = vm.addr(APPROVER_A_KEY);
        address addrB = vm.addr(APPROVER_B_KEY);
        // Swapped order passes the higher-address signer first; the second recover triggers ApproverOrderInvalid.
        address expectedInvalidSigner = addrA < addrB ? addrA : addrB;
        (sigs[0], sigs[1]) = (sigs[1], sigs[0]);
        vm.prank(authorizer);
        vm.expectRevert(
            abi.encodeWithSelector(AegoraPaymentManager.ApproverOrderInvalid.selector, expectedInvalidSigner)
        );
        pm.authorize(p, sigs);
    }

    function test_authorize_junkSignatureReverts() public {
        bytes32 payControl = keccak256("pay:junk-control");
        IAegoraPaymentManager.AuthorizationParams memory control = _params(payControl, AUTONOMOUS + 1, false);
        uint256[] memory keys = new uint256[](2);
        keys[0] = APPROVER_A_KEY;
        keys[1] = APPROVER_C_KEY;
        bytes[] memory validSigs = _sortedApprovals(keys, pm.hashPaymentApproval(control));
        vm.prank(authorizer);
        pm.authorize(control, validSigs);
        assertEq(pm.getAuthorization(payControl).approverCount, 2);

        IAegoraPaymentManager.AuthorizationParams memory p = _params(PAY_1, AUTONOMOUS + 1, false);
        bytes[] memory sigs = new bytes[](2);
        sigs[0] = hex"00";
        sigs[1] = new bytes(65);
        vm.prank(authorizer);
        vm.expectRevert(abi.encodeWithSelector(ECDSA.ECDSAInvalidSignatureLength.selector, uint256(1)));
        pm.authorize(p, sigs);
    }

    function test_authorize_duplicateSignerReverts() public {
        IAegoraPaymentManager.AuthorizationParams memory p = _params(PAY_1, AUTONOMOUS + 1, false);
        uint256[] memory keys = new uint256[](2);
        keys[0] = APPROVER_A_KEY;
        keys[1] = APPROVER_A_KEY;
        bytes[] memory sigs = _sortedApprovals(keys, pm.hashPaymentApproval(p));
        vm.prank(authorizer);
        vm.expectRevert(
            abi.encodeWithSelector(AegoraPaymentManager.ApproverOrderInvalid.selector, vm.addr(APPROVER_A_KEY))
        );
        pm.authorize(p, sigs);
    }

    function test_authorize_signatureOverDifferentAmountIsRejected() public {
        bytes32 payControl = keccak256("pay:amount-control");
        IAegoraPaymentManager.AuthorizationParams memory signedFor = _params(payControl, AUTONOMOUS + 1, false);
        uint256[] memory keys = new uint256[](2);
        keys[0] = APPROVER_A_KEY;
        keys[1] = APPROVER_B_KEY;
        bytes[] memory sigs = _sortedApprovals(keys, pm.hashPaymentApproval(signedFor));

        vm.prank(authorizer);
        pm.authorize(signedFor, sigs);
        assertEq(pm.getAuthorization(payControl).approverCount, 2);

        IAegoraPaymentManager.AuthorizationParams memory tampered = _params(PAY_1, AUTONOMOUS + 2, false);
        address invalidSigner = ECDSA.recover(pm.hashPaymentApproval(tampered), sigs[0]);
        vm.prank(authorizer);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.NotWorkspaceApprover.selector, invalidSigner));
        pm.authorize(tampered, sigs);
    }

    function test_authorize_tamperedRequestFingerprintIsRejected() public {
        bytes32 payControl = keccak256("pay:fp-control");
        IAegoraPaymentManager.AuthorizationParams memory p = _params(payControl, AUTONOMOUS + 1, false);
        uint256[] memory keys = new uint256[](2);
        keys[0] = APPROVER_A_KEY;
        keys[1] = APPROVER_C_KEY;
        bytes[] memory sigs = _sortedApprovals(keys, pm.hashPaymentApproval(p));

        vm.prank(authorizer);
        pm.authorize(p, sigs);

        IAegoraPaymentManager.AuthorizationParams memory tampered = _params(PAY_1, AUTONOMOUS + 1, false);
        tampered.requestFingerprint = keccak256("other-request");
        address invalidSigner = ECDSA.recover(pm.hashPaymentApproval(tampered), sigs[0]);
        vm.prank(authorizer);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.NotWorkspaceApprover.selector, invalidSigner));
        pm.authorize(tampered, sigs);
    }

    function test_authorize_tamperedHookIsRejected() public {
        address hookAddr = makeAddr("hook");
        vm.prank(admin);
        registry.setHookAllowed(hookAddr, true);

        bytes32 payControl = keccak256("pay:hook-control");
        IAegoraPaymentManager.AuthorizationParams memory p = _params(payControl, AUTONOMOUS + 1, false);
        uint256[] memory keys = new uint256[](2);
        keys[0] = APPROVER_A_KEY;
        keys[1] = APPROVER_C_KEY;
        bytes[] memory sigs = _sortedApprovals(keys, pm.hashPaymentApproval(p));

        vm.prank(authorizer);
        pm.authorize(p, sigs);

        IAegoraPaymentManager.AuthorizationParams memory tampered = _params(PAY_1, AUTONOMOUS + 1, false);
        tampered.hook = hookAddr;
        tampered.hookDataHash = keccak256("data");
        address invalidSigner = ECDSA.recover(pm.hashPaymentApproval(tampered), sigs[0]);
        vm.prank(authorizer);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.NotWorkspaceApprover.selector, invalidSigner));
        pm.authorize(tampered, sigs);
    }

    function test_authorize_nonApproverSignatureReverts() public {
        uint256 outsiderKey = 0xDEAD;
        IAegoraPaymentManager.AuthorizationParams memory p = _params(PAY_1, AUTONOMOUS + 1, false);
        uint256[] memory keys = new uint256[](2);
        keys[0] = APPROVER_A_KEY;
        keys[1] = outsiderKey;
        bytes[] memory sigs = _sortedApprovals(keys, pm.hashPaymentApproval(p));
        vm.prank(authorizer);
        vm.expectRevert(
            abi.encodeWithSelector(AegoraPaymentManager.NotWorkspaceApprover.selector, vm.addr(outsiderKey))
        );
        pm.authorize(p, sigs);
    }

    function test_authorize_blockedWhenPaused() public {
        bytes[] memory none = new bytes[](0);
        vm.prank(pauser);
        pm.pause();
        vm.prank(authorizer);
        vm.expectRevert(abi.encodeWithSelector(Pausable.EnforcedPause.selector));
        pm.authorize(_params(PAY_1, AUTONOMOUS, false), none);
    }

    function test_authorize_expiredAtSubmissionReverts() public {
        IAegoraPaymentManager.AuthorizationParams memory p = _params(PAY_1, AUTONOMOUS, false);
        p.expiresAt = uint64(block.timestamp);
        bytes[] memory none = new bytes[](0);
        vm.prank(authorizer);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.AlreadyExpired.selector, uint64(block.timestamp)));
        pm.authorize(p, none);
    }

    function test_authorize_hookNotAllowedReverts() public {
        IAegoraPaymentManager.AuthorizationParams memory p = _params(PAY_1, AUTONOMOUS, false);
        p.hook = makeAddr("unlisted");
        p.hookDataHash = bytes32(0);
        bytes[] memory none = new bytes[](0);
        vm.prank(authorizer);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.HookNotAllowed.selector, p.hook));
        pm.authorize(p, none);
    }

    function test_authorize_hookDataWithoutHookReverts() public {
        IAegoraPaymentManager.AuthorizationParams memory p = _params(PAY_1, AUTONOMOUS, false);
        p.hook = address(0);
        p.hookDataHash = keccak256("x");
        bytes[] memory none = new bytes[](0);
        vm.prank(authorizer);
        vm.expectRevert(AegoraPaymentManager.HookDataHashMismatch.selector);
        pm.authorize(p, none);
    }

    // ------------------------------------------------------------ consume / revoke

    function _authorizedAutonomous() internal {
        bytes[] memory none = new bytes[](0);
        vm.prank(authorizer);
        pm.authorize(_params(PAY_1, 10e6, false), none);
    }

    function test_consume_exactMatchSucceeds() public {
        _authorizedAutonomous();
        vm.prank(settler);
        pm.consume(PAY_1, AGENT, payTo, address(usdc), 10e6, address(0), bytes32(0));
        assertEq(uint8(pm.getAuthorization(PAY_1).status), uint8(IAegoraPaymentManager.AuthStatus.Consumed));
    }

    function test_consume_replayReverts() public {
        _authorizedAutonomous();
        vm.startPrank(settler);
        pm.consume(PAY_1, AGENT, payTo, address(usdc), 10e6, address(0), bytes32(0));
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.NotAuthorized.selector, PAY_1));
        pm.consume(PAY_1, AGENT, payTo, address(usdc), 10e6, address(0), bytes32(0));
        vm.stopPrank();
    }

    function test_consume_wrongAmountReverts() public {
        _authorizedAutonomous();
        vm.prank(settler);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.BindingMismatch.selector, PAY_1));
        pm.consume(PAY_1, AGENT, payTo, address(usdc), 10e6 + 1, address(0), bytes32(0));
    }

    function test_consume_wrongPayToAfterAuthorizeReverts() public {
        _authorizedAutonomous();
        vm.prank(settler);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.BindingMismatch.selector, PAY_1));
        pm.consume(PAY_1, AGENT, stranger, address(usdc), 10e6, address(0), bytes32(0));
    }

    function test_consume_reverifiesLoweredHardLimit() public {
        _authorizedAutonomous();
        vm.prank(registrar);
        registry.setAgentAssetLimits(AGENT, address(usdc), 5e6, 1e6);
        vm.prank(settler);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.HardLimitExceeded.selector, 10e6, 5e6));
        pm.consume(PAY_1, AGENT, payTo, address(usdc), 10e6, address(0), bytes32(0));
    }

    function test_consume_afterProviderRevokedReverts() public {
        _authorizedAutonomous();
        vm.prank(registrar);
        registry.setProviderStatus(WORKSPACE, PROVIDER, IAegoraRegistry.EntityStatus.Revoked);
        vm.prank(settler);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.ProviderNotActive.selector, PROVIDER));
        pm.consume(PAY_1, AGENT, payTo, address(usdc), 10e6, address(0), bytes32(0));
    }

    function test_consume_afterAssetRemovedFromAllowlistReverts() public {
        _authorizedAutonomous();
        vm.prank(admin);
        registry.setAssetAllowed(address(usdc), false);
        vm.prank(settler);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.AssetNotAllowed.selector, address(usdc)));
        pm.consume(PAY_1, AGENT, payTo, address(usdc), 10e6, address(0), bytes32(0));
    }

    function test_consume_afterPolicyRevokedReverts() public {
        _authorizedAutonomous();
        vm.prank(registrar);
        registry.revokePolicy(AGENT);
        vm.prank(settler);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.PolicyNotLive.selector, AGENT));
        pm.consume(PAY_1, AGENT, payTo, address(usdc), 10e6, address(0), bytes32(0));
    }

    function test_consume_afterRevokeReverts() public {
        _authorizedAutonomous();
        vm.prank(authorizer);
        pm.revoke(PAY_1);
        vm.prank(settler);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.NotAuthorized.selector, PAY_1));
        pm.consume(PAY_1, AGENT, payTo, address(usdc), 10e6, address(0), bytes32(0));
    }

    function test_revoke_strangerReverts() public {
        _authorizedAutonomous();
        vm.prank(stranger);
        vm.expectRevert(AegoraPaymentManager.NoRevokeRole.selector);
        pm.revoke(PAY_1);
    }

    function test_consume_afterAgentPausedReverts() public {
        _authorizedAutonomous();
        vm.prank(registrar);
        registry.setAgentStatus(AGENT, IAegoraRegistry.EntityStatus.Paused);
        vm.prank(settler);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.AgentNotActive.selector, AGENT));
        pm.consume(PAY_1, AGENT, payTo, address(usdc), 10e6, address(0), bytes32(0));
    }

    function test_consume_afterPolicyVersionBumpReverts() public {
        _authorizedAutonomous();
        vm.prank(registrar);
        registry.anchorPolicy(AGENT, keccak256("policy:v2"), 2, 0);
        vm.prank(settler);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.PolicyMismatch.selector, AGENT));
        pm.consume(PAY_1, AGENT, payTo, address(usdc), 10e6, address(0), bytes32(0));
    }

    function test_consume_afterExpiryReverts() public {
        _authorizedAutonomous();
        vm.warp(block.timestamp + 2 days);
        vm.prank(settler);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.AuthorizationExpired.selector, PAY_1));
        pm.consume(PAY_1, AGENT, payTo, address(usdc), 10e6, address(0), bytes32(0));
    }

    function test_consume_afterChainIdChangeReverts() public {
        _authorizedAutonomous();
        vm.chainId(84532);
        vm.prank(settler);
        vm.expectRevert(AegoraPaymentManager.ChainMismatch.selector);
        pm.consume(PAY_1, AGENT, payTo, address(usdc), 10e6, address(0), bytes32(0));
    }

    function test_consume_requiresSettlerRole() public {
        _authorizedAutonomous();
        bytes32 settlerRole = pm.SETTLER_ROLE();
        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, stranger, settlerRole)
        );
        pm.consume(PAY_1, AGENT, payTo, address(usdc), 10e6, address(0), bytes32(0));
    }

    function test_pause_blocksConsumeButNotRevoke() public {
        _authorizedAutonomous();
        vm.prank(pauser);
        pm.pause();
        vm.prank(settler);
        vm.expectRevert(abi.encodeWithSelector(Pausable.EnforcedPause.selector));
        pm.consume(PAY_1, AGENT, payTo, address(usdc), 10e6, address(0), bytes32(0));
        vm.prank(pauser);
        pm.revoke(PAY_1);
        assertEq(uint8(pm.getAuthorization(PAY_1).status), uint8(IAegoraPaymentManager.AuthStatus.Revoked));
    }

    function test_isReadyForSettlement_falseAfterRevoke() public {
        _authorizedAutonomous();
        assertTrue(pm.isReadyForSettlement(PAY_1, AGENT, payTo, address(usdc), 10e6, address(0), bytes32(0)));
        vm.prank(authorizer);
        pm.revoke(PAY_1);
        assertFalse(pm.isReadyForSettlement(PAY_1, AGENT, payTo, address(usdc), 10e6, address(0), bytes32(0)));
    }

    // ------------------------------------------------------------ ERC-1271 smart-wallet approvals

    function test_authorizeWithApprovers_erc1271AndEoaMixedSucceeds() public {
        address approverA = vm.addr(APPROVER_A_KEY);
        address approverB = vm.addr(APPROVER_B_KEY);
        MockERC1271Wallet smartApprover = new MockERC1271Wallet(approverA);
        vm.prank(registrar);
        registry.setWorkspaceApprover(WORKSPACE, address(smartApprover), true);

        IAegoraPaymentManager.AuthorizationParams memory p = _params(PAY_1, 300e6, true);
        bytes32 digest = pm.hashPaymentApproval(p);
        (uint8 v1, bytes32 r1, bytes32 s1) = vm.sign(APPROVER_A_KEY, digest);
        bytes memory smartSig = abi.encodePacked(r1, s1, v1);
        (uint8 v2, bytes32 r2, bytes32 s2) = vm.sign(APPROVER_B_KEY, digest);
        bytes memory eoaSig = abi.encodePacked(r2, s2, v2);

        address[] memory signers = new address[](2);
        bytes[] memory sigs = new bytes[](2);
        if (address(smartApprover) < approverB) {
            signers[0] = address(smartApprover);
            sigs[0] = smartSig;
            signers[1] = approverB;
            sigs[1] = eoaSig;
        } else {
            signers[0] = approverB;
            sigs[0] = eoaSig;
            signers[1] = address(smartApprover);
            sigs[1] = smartSig;
        }

        vm.prank(authorizer);
        pm.authorizeWithApprovers(p, signers, sigs);
        assertEq(pm.getAuthorization(PAY_1).approverCount, 2);
    }

    function test_authorizeWithApprovers_invalidErc1271SignatureReverts() public {
        address approverA = vm.addr(APPROVER_A_KEY);
        MockERC1271Wallet smartApprover = new MockERC1271Wallet(approverA);
        vm.startPrank(registrar);
        registry.setWorkspaceApprover(WORKSPACE, address(smartApprover), true);
        registry.setWorkspaceApprovalThreshold(WORKSPACE, 1);
        vm.stopPrank();

        IAegoraPaymentManager.AuthorizationParams memory p = _params(PAY_1, 300e6, true);
        bytes32 digest = pm.hashPaymentApproval(p);
        // Signed by APPROVER_B_KEY, not smartApprover's owner (approverA).
        (uint8 v2, bytes32 r2, bytes32 s2) = vm.sign(APPROVER_B_KEY, digest);
        bytes memory badSig = abi.encodePacked(r2, s2, v2);

        address[] memory signers = new address[](1);
        bytes[] memory sigs = new bytes[](1);
        signers[0] = address(smartApprover);
        sigs[0] = badSig;

        vm.prank(authorizer);
        vm.expectRevert(
            abi.encodeWithSelector(AegoraPaymentManager.InvalidApproverSignature.selector, address(smartApprover))
        );
        pm.authorizeWithApprovers(p, signers, sigs);
    }

    function test_authorizeWithApprovers_lengthMismatchReverts() public {
        IAegoraPaymentManager.AuthorizationParams memory p = _params(PAY_1, 300e6, true);
        address[] memory signers = new address[](1);
        bytes[] memory sigs = new bytes[](0);
        signers[0] = vm.addr(APPROVER_A_KEY);

        vm.prank(authorizer);
        vm.expectRevert(AegoraPaymentManager.ApproverLengthMismatch.selector);
        pm.authorizeWithApprovers(p, signers, sigs);
    }

    /// @dev Builds approver addresses and EIP-712 signatures, sorted by strictly ascending address.
    function _entryPointApprovals(uint256[] memory keys, bytes32 digest)
        internal
        returns (address[] memory signers, bytes[] memory sigs)
    {
        signers = new address[](keys.length);
        sigs = new bytes[](keys.length);
        for (uint256 i; i < keys.length; ++i) {
            signers[i] = vm.addr(keys[i]);
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(keys[i], digest);
            sigs[i] = abi.encodePacked(r, s, v);
        }
        for (uint256 i = 1; i < signers.length; ++i) {
            for (uint256 j = i; j > 0 && signers[j - 1] > signers[j]; --j) {
                (signers[j - 1], signers[j]) = (signers[j], signers[j - 1]);
                (sigs[j - 1], sigs[j]) = (sigs[j], sigs[j - 1]);
            }
        }
    }

    function test_authorizeWithApprovers_autonomousPaymentNeedsNoApprovers() public {
        address[] memory signers = new address[](0);
        bytes[] memory sigs = new bytes[](0);
        vm.prank(authorizer);
        pm.authorizeWithApprovers(_params(PAY_1, 10e6, false), signers, sigs);
        assertEq(pm.getAuthorization(PAY_1).approverCount, 0);
    }

    function test_authorizeWithApprovers_unexpectedApprovalsRevertWhenNotRequired() public {
        IAegoraPaymentManager.AuthorizationParams memory p = _params(PAY_1, 10e6, false);
        uint256[] memory keys = new uint256[](1);
        keys[0] = APPROVER_A_KEY;
        (address[] memory signers, bytes[] memory sigs) = _entryPointApprovals(keys, pm.hashPaymentApproval(p));
        vm.prank(authorizer);
        vm.expectRevert(AegoraPaymentManager.UnexpectedApprovals.selector);
        pm.authorizeWithApprovers(p, signers, sigs);
    }

    function test_authorizeWithApprovers_thresholdShortfallReverts() public {
        // setUp sets the workspace threshold to 2; one approver is not enough.
        IAegoraPaymentManager.AuthorizationParams memory p = _params(PAY_1, AUTONOMOUS + 1, false);
        uint256[] memory keys = new uint256[](1);
        keys[0] = APPROVER_A_KEY;
        (address[] memory signers, bytes[] memory sigs) = _entryPointApprovals(keys, pm.hashPaymentApproval(p));
        vm.prank(authorizer);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.ApprovalsRequired.selector, 2, 1));
        pm.authorizeWithApprovers(p, signers, sigs);
    }

    function test_authorizeWithApprovers_outOfOrderApproversRevert() public {
        IAegoraPaymentManager.AuthorizationParams memory p = _params(PAY_1, AUTONOMOUS + 1, false);
        uint256[] memory keys = new uint256[](2);
        keys[0] = APPROVER_A_KEY;
        keys[1] = APPROVER_B_KEY;
        (address[] memory signers, bytes[] memory sigs) = _entryPointApprovals(keys, pm.hashPaymentApproval(p));
        address lower = signers[0] < signers[1] ? signers[0] : signers[1];
        // Swap so the higher address comes first; the lower address then violates strict ascending order.
        (signers[0], signers[1]) = (signers[1], signers[0]);
        (sigs[0], sigs[1]) = (sigs[1], sigs[0]);
        vm.prank(authorizer);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.ApproverOrderInvalid.selector, lower));
        pm.authorizeWithApprovers(p, signers, sigs);
    }

    function test_authorizeWithApprovers_nonApproverReverts() public {
        uint256 outsiderKey = 0xDEAD;
        IAegoraPaymentManager.AuthorizationParams memory p = _params(PAY_1, AUTONOMOUS + 1, false);
        uint256[] memory keys = new uint256[](2);
        keys[0] = APPROVER_A_KEY;
        keys[1] = outsiderKey;
        (address[] memory signers, bytes[] memory sigs) = _entryPointApprovals(keys, pm.hashPaymentApproval(p));
        vm.prank(authorizer);
        vm.expectRevert(
            abi.encodeWithSelector(AegoraPaymentManager.NotWorkspaceApprover.selector, vm.addr(outsiderKey))
        );
        pm.authorizeWithApprovers(p, signers, sigs);
    }

    function test_authorizeWithApprovers_zeroAddressApproverReverts() public {
        IAegoraPaymentManager.AuthorizationParams memory p = _params(PAY_1, AUTONOMOUS + 1, false);
        address[] memory signers = new address[](2);
        bytes[] memory sigs = new bytes[](2);
        signers[0] = address(0);
        signers[1] = vm.addr(APPROVER_A_KEY);
        sigs[0] = "";
        uint256[] memory keys = new uint256[](1);
        keys[0] = APPROVER_A_KEY;
        (, bytes[] memory signedA) = _entryPointApprovals(keys, pm.hashPaymentApproval(p));
        sigs[1] = signedA[0];
        // The zero address fails the strict-ascending check (0 <= 0) before any signature is read.
        vm.prank(authorizer);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.ApproverOrderInvalid.selector, address(0)));
        pm.authorizeWithApprovers(p, signers, sigs);
    }
}
