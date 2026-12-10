// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ProtocolFixture} from "../helpers/ProtocolFixture.sol";
import {AegoraEscrowHook} from "../../src/hooks/AegoraEscrowHook.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";

contract AegoraEscrowHookTest is ProtocolFixture {
    address internal evaluator = makeAddr("evaluator");
    address internal funder = makeAddr("funder");
    bytes32 internal constant TERMS = keccak256("terms:v1");
    bytes32 internal constant DELIVERABLE = keccak256("deliverable");
    bytes32 internal constant REASON = keccak256("reason");
    uint256 internal constant ESCROW_AMOUNT = 200e6;
    uint64 internal deadline;

    function setUp() public {
        _deployCore();
        usdc.mint(funder, 10_000e6);
        vm.startPrank(funder);
        usdc.approve(address(vault), type(uint256).max);
        vault.deposit(AGENT, address(usdc), 2_000e6);
        vm.stopPrank();
        deadline = uint64(block.timestamp + 3 days);
    }

    function _fund(bytes32 id) internal {
        bytes memory data = abi.encode(evaluator, deadline, TERMS);
        _authorizeApprovedWithHook(id, ESCROW_AMOUNT, data);
        vm.prank(executor);
        vault.executePayment(id, AGENT, address(usdc), payTo, ESCROW_AMOUNT, address(escrow), data);
    }

    function _authorizeApprovedWithHook(bytes32 id, uint256 amount, bytes memory data) internal {
        // Escrow amount is above the autonomous limit, so it requires two approver signatures.
        _authorizeApprovedFull(id, amount, address(escrow), keccak256(data));
    }

    function test_fundingCreatesFundedEscrow() public {
        _fund(bytes32("e1"));
        AegoraEscrowHook.EscrowRecord memory r = escrow.getEscrow(bytes32("e1"));
        assertEq(uint8(r.status), uint8(AegoraEscrowHook.EscrowStatus.Funded));
        assertEq(r.evaluator, evaluator);
        assertEq(r.amount, ESCROW_AMOUNT);
        assertEq(escrow.totalEscrowed(address(usdc)), ESCROW_AMOUNT);
    }

    function test_happyPath_submitThenReleaseByEvaluator() public {
        _fund(bytes32("e2"));
        vm.prank(payTo);
        escrow.submitDeliverable(bytes32("e2"), DELIVERABLE);
        vm.prank(evaluator);
        escrow.release(bytes32("e2"));
        assertEq(usdc.balanceOf(payTo), ESCROW_AMOUNT);
        assertEq(escrow.totalEscrowed(address(usdc)), 0);
        assertEq(uint8(escrow.getEscrow(bytes32("e2")).status), uint8(AegoraEscrowHook.EscrowStatus.Released));
    }

    function test_releaseByActiveWorkspaceApprover() public {
        _fund(bytes32("e3"));
        vm.prank(vm.addr(APPROVER_A_KEY));
        escrow.release(bytes32("e3"));
        assertEq(usdc.balanceOf(payTo), ESCROW_AMOUNT);
    }

    function test_releaseByStrangerReverts() public {
        _fund(bytes32("e4"));
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(AegoraEscrowHook.NotReleaser.selector, stranger));
        escrow.release(bytes32("e4"));
    }

    function test_submitByNonProviderReverts() public {
        _fund(bytes32("e5"));
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(AegoraEscrowHook.NotDeliverer.selector, stranger));
        escrow.submitDeliverable(bytes32("e5"), DELIVERABLE);
    }

    function test_disputeFreezesRelease() public {
        _fund(bytes32("e6"));
        vm.prank(evaluator);
        escrow.dispute(bytes32("e6"), REASON);
        vm.prank(evaluator);
        vm.expectRevert(
            abi.encodeWithSelector(
                AegoraEscrowHook.InvalidState.selector, bytes32("e6"), AegoraEscrowHook.EscrowStatus.Disputed
            )
        );
        escrow.release(bytes32("e6"));
    }

    function test_resolveDisputeRefundsVaultAndRestoresBalance() public {
        _fund(bytes32("e7"));
        uint256 vaultBefore = vault.balanceOf(AGENT, address(usdc));
        vm.prank(evaluator);
        escrow.dispute(bytes32("e7"), REASON);
        vm.prank(disputeResolver);
        escrow.resolveDispute(bytes32("e7"), false);
        assertEq(vault.balanceOf(AGENT, address(usdc)), vaultBefore + ESCROW_AMOUNT);
        assertEq(escrow.totalEscrowed(address(usdc)), 0);
        assertEq(uint8(escrow.getEscrow(bytes32("e7")).status), uint8(AegoraEscrowHook.EscrowStatus.Refunded));
    }

    function test_resolveDisputeReleaseToProvider() public {
        _fund(bytes32("e8"));
        vm.prank(evaluator);
        escrow.dispute(bytes32("e8"), REASON);
        vm.prank(disputeResolver);
        escrow.resolveDispute(bytes32("e8"), true);
        assertEq(usdc.balanceOf(payTo), ESCROW_AMOUNT);
    }

    function test_resolveDisputeRequiresResolverRole() public {
        _fund(bytes32("e9"));
        vm.prank(evaluator);
        escrow.dispute(bytes32("e9"), REASON);
        bytes32 resolverRole = escrow.DISPUTE_RESOLVER_ROLE();
        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, stranger, resolverRole)
        );
        escrow.resolveDispute(bytes32("e9"), true);
    }

    function test_refundExpiredFundedAfterDeadlineDoesNotResetSpent() public {
        // Use a same-calendar-day deadline so `spentToday` still refers to the payment day after warp.
        uint64 localDeadline = uint64(block.timestamp + 1 hours);
        bytes memory data = abi.encode(evaluator, localDeadline, TERMS);
        _authorizeApprovedFull(bytes32("e10"), ESCROW_AMOUNT, address(escrow), keccak256(data));
        vm.prank(executor);
        vault.executePayment(bytes32("e10"), AGENT, address(usdc), payTo, ESCROW_AMOUNT, address(escrow), data);

        uint256 spentBefore = vault.spentToday(AGENT, address(usdc));
        vm.warp(localDeadline + 1);
        escrow.refundExpired(bytes32("e10"));
        assertEq(vault.spentToday(AGENT, address(usdc)), spentBefore);
        assertEq(vault.balanceOf(AGENT, address(usdc)), 2_000e6);
        assertEq(uint8(escrow.getEscrow(bytes32("e10")).status), uint8(AegoraEscrowHook.EscrowStatus.Refunded));
    }

    function test_refundExpiredBeforeDeadlineReverts() public {
        _fund(bytes32("e11"));
        vm.expectRevert(abi.encodeWithSelector(AegoraEscrowHook.DeadlineNotPassed.selector, bytes32("e11")));
        escrow.refundExpired(bytes32("e11"));
    }

    function test_refundExpiredSubmittedNeedsSevenDayGrace() public {
        _fund(bytes32("e12"));
        vm.prank(payTo);
        escrow.submitDeliverable(bytes32("e12"), DELIVERABLE);
        vm.warp(deadline + 1 days);
        vm.expectRevert(abi.encodeWithSelector(AegoraEscrowHook.DeadlineNotPassed.selector, bytes32("e12")));
        escrow.refundExpired(bytes32("e12"));
        vm.warp(deadline + 7 days + 1);
        escrow.refundExpired(bytes32("e12"));
        assertEq(uint8(escrow.getEscrow(bytes32("e12")).status), uint8(AegoraEscrowHook.EscrowStatus.Refunded));
    }

    function test_onSettledOnlyCallableByVault() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(AegoraEscrowHook.OnlyVault.selector, stranger));
        escrow.onSettled(
            bytes32("x"), WORKSPACE, AGENT, payTo, address(usdc), 1, abi.encode(evaluator, deadline, TERMS)
        );
    }

    function test_onSettledSolvencyBoundary() public {
        bytes memory data = abi.encode(evaluator, deadline, TERMS);

        // Escrow holds one base unit less than the claimed amount: the credit must be rejected.
        usdc.mint(address(escrow), ESCROW_AMOUNT - 1);
        vm.prank(address(vault));
        vm.expectRevert(abi.encodeWithSelector(AegoraEscrowHook.Insolvent.selector, address(usdc)));
        escrow.onSettled(bytes32("ins1"), WORKSPACE, AGENT, payTo, address(usdc), ESCROW_AMOUNT, data);
        assertEq(escrow.totalEscrowed(address(usdc)), 0);

        // Exactly enough backing: the credit must be accepted.
        usdc.mint(address(escrow), 1);
        vm.prank(address(vault));
        escrow.onSettled(bytes32("ins1"), WORKSPACE, AGENT, payTo, address(usdc), ESCROW_AMOUNT, data);
        assertEq(escrow.totalEscrowed(address(usdc)), ESCROW_AMOUNT);
    }

    function test_onSettledRejectsZeroEvaluatorAndPastDeadline() public {
        // Only the vault can call onSettled. Exercise the validation through a real vault call.
        bytes memory badEvaluator = abi.encode(address(0), deadline, TERMS);
        _authorizeApprovedFull(bytes32("bad1"), ESCROW_AMOUNT, address(escrow), keccak256(badEvaluator));
        vm.prank(executor);
        vm.expectRevert(AegoraEscrowHook.ZeroEvaluator.selector);
        vault.executePayment(bytes32("bad1"), AGENT, address(usdc), payTo, ESCROW_AMOUNT, address(escrow), badEvaluator);

        bytes memory pastDeadline = abi.encode(evaluator, uint64(block.timestamp), TERMS);
        _authorizeApprovedFull(bytes32("bad2"), ESCROW_AMOUNT, address(escrow), keccak256(pastDeadline));
        vm.prank(executor);
        vm.expectRevert(abi.encodeWithSelector(AegoraEscrowHook.DeadlineNotInFuture.selector, uint64(block.timestamp)));
        vault.executePayment(bytes32("bad2"), AGENT, address(usdc), payTo, ESCROW_AMOUNT, address(escrow), pastDeadline);
    }

    function test_pauseBlocksRelease() public {
        _fund(bytes32("e13"));
        vm.prank(pauser);
        escrow.pause();
        vm.prank(evaluator);
        vm.expectRevert(abi.encodeWithSelector(Pausable.EnforcedPause.selector));
        escrow.release(bytes32("e13"));
    }

    function test_delistedHookStillRefundsOpenEscrow() public {
        uint64 localDeadline = uint64(block.timestamp + 1 hours);
        bytes memory data = abi.encode(evaluator, localDeadline, TERMS);
        _authorizeApprovedFull(bytes32("e14"), ESCROW_AMOUNT, address(escrow), keccak256(data));
        vm.prank(executor);
        vault.executePayment(bytes32("e14"), AGENT, address(usdc), payTo, ESCROW_AMOUNT, address(escrow), data);
        uint256 vaultBefore = vault.balanceOf(AGENT, address(usdc));

        vm.prank(admin);
        registry.setHookAllowed(address(escrow), false);

        vm.warp(localDeadline + 1);
        escrow.refundExpired(bytes32("e14"));
        assertEq(vault.balanceOf(AGENT, address(usdc)), vaultBefore + ESCROW_AMOUNT);
        assertEq(escrow.totalEscrowed(address(usdc)), 0);
        assertEq(uint8(escrow.getEscrow(bytes32("e14")).status), uint8(AegoraEscrowHook.EscrowStatus.Refunded));
    }

    function test_disputedEscrowRefundsAfterTimeout() public {
        bytes32 pid = bytes32("e15");
        _fund(pid);
        uint256 vaultBefore = vault.balanceOf(AGENT, address(usdc));

        vm.prank(evaluator);
        escrow.dispute(pid, keccak256("non-delivery"));
        uint64 disputedAt = escrow.getEscrow(pid).disputedAt;
        assertEq(disputedAt, uint64(block.timestamp));

        // Before DISPUTE_TIMEOUT expires, permissionless refund must revert.
        vm.warp(uint256(disputedAt) + escrow.DISPUTE_TIMEOUT());
        vm.expectRevert(abi.encodeWithSelector(AegoraEscrowHook.DeadlineNotPassed.selector, pid));
        escrow.refundExpired(pid);

        // After DISPUTE_TIMEOUT expires, anyone can refund to the SpendVault so funds cannot lock.
        vm.warp(uint256(disputedAt) + escrow.DISPUTE_TIMEOUT() + 1);
        vm.prank(stranger);
        escrow.refundExpired(pid);

        assertEq(vault.balanceOf(AGENT, address(usdc)), vaultBefore + ESCROW_AMOUNT);
        assertEq(escrow.totalEscrowed(address(usdc)), 0);
        assertEq(uint8(escrow.getEscrow(pid).status), uint8(AegoraEscrowHook.EscrowStatus.Refunded));
    }
}
