// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ProtocolFixture} from "../helpers/ProtocolFixture.sol";
import {AegoraSpendVault} from "../../src/AegoraSpendVault.sol";
import {MockSettlementHook} from "../mocks/MockSettlementHook.sol";
import {FeeOnTransferToken} from "../mocks/FeeOnTransferToken.sol";

contract AegoraSpendVaultExecutionTest is ProtocolFixture {
    MockSettlementHook internal hook;
    address internal funder = makeAddr("funder");

    function setUp() public {
        _deployCore();
        hook = new MockSettlementHook();
        vm.prank(admin);
        registry.setHookAllowed(address(hook), true);
        usdc.mint(funder, 10_000e6);
        vm.startPrank(funder);
        usdc.approve(address(vault), type(uint256).max);
        vault.deposit(AGENT, address(usdc), 2_000e6);
        vm.stopPrank();
    }

    function test_instantSettlementTransfersToPayTo() public {
        _authorizeAutonomous(bytes32("p1"), address(usdc), 50e6, address(0), bytes32(0));
        vm.prank(executor);
        vault.executePayment(bytes32("p1"), AGENT, address(usdc), payTo, 50e6, address(0), "");
        assertEq(usdc.balanceOf(payTo), 50e6);
        assertEq(vault.balanceOf(AGENT, address(usdc)), 1_950e6);
        assertEq(vault.spentToday(AGENT, address(usdc)), 50e6);
    }

    function test_hookSettlementRoutesToHookAndCallsOnSettled() public {
        bytes memory data = abi.encode(stranger, uint64(block.timestamp + 1 days), keccak256("terms"));
        bytes32 dataHash = keccak256(data);
        _authorizeAutonomous(bytes32("p2"), address(usdc), 40e6, address(hook), dataHash);
        vm.prank(executor);
        vault.executePayment(bytes32("p2"), AGENT, address(usdc), payTo, 40e6, address(hook), data);
        assertEq(usdc.balanceOf(address(hook)), 40e6);
        assertEq(hook.callCount(), 1);
        assertEq(usdc.balanceOf(payTo), 0);
    }

    function test_hookWithoutAllowlistReverts() public {
        MockSettlementHook rogue = new MockSettlementHook();
        bytes memory data = abi.encode(stranger, uint64(block.timestamp + 1 days), keccak256("t"));
        vm.prank(admin);
        registry.setHookAllowed(address(rogue), true);
        _authorizeAutonomous(bytes32("p3"), address(usdc), 1e6, address(rogue), keccak256(data));
        vm.prank(admin);
        registry.setHookAllowed(address(rogue), false);
        vm.prank(executor);
        // SpendVault.executePayment re-checks the hook allowlist before transfer; PaymentManager.consume also
        // re-checks and would roll back the whole tx if the vault check were absent.
        vm.expectRevert(abi.encodeWithSelector(AegoraSpendVault.HookNotAllowed.selector, address(rogue)));
        vault.executePayment(bytes32("p3"), AGENT, address(usdc), payTo, 1e6, address(rogue), data);
    }

    function test_hookDataWithoutHookReverts() public {
        _authorizeAutonomous(bytes32("p4"), address(usdc), 1e6, address(0), bytes32(0));
        vm.prank(executor);
        vm.expectRevert(AegoraSpendVault.UnexpectedHookData.selector);
        vault.executePayment(bytes32("p4"), AGENT, address(usdc), payTo, 1e6, address(0), hex"01");
    }

    function test_executeRequiresExecutorRole() public {
        _authorizeAutonomous(bytes32("p5"), address(usdc), 1e6, address(0), bytes32(0));
        vm.prank(stranger);
        vm.expectRevert();
        vault.executePayment(bytes32("p5"), AGENT, address(usdc), payTo, 1e6, address(0), "");
    }

    function test_dailyCapBlocksOverspendAndResetsNextDay() public {
        vm.prank(fundManager);
        vault.setDailyLimit(AGENT, address(usdc), 100e6);
        _authorizeAutonomous(bytes32("d1"), address(usdc), 60e6, address(0), bytes32(0));
        _authorizeAutonomous(bytes32("d2"), address(usdc), 60e6, address(0), bytes32(0));
        vm.startPrank(executor);
        vault.executePayment(bytes32("d1"), AGENT, address(usdc), payTo, 60e6, address(0), "");
        vm.expectRevert(
            abi.encodeWithSelector(AegoraSpendVault.DailyLimitExceeded.selector, AGENT, address(usdc), 60e6, 40e6)
        );
        vault.executePayment(bytes32("d2"), AGENT, address(usdc), payTo, 60e6, address(0), "");
        vm.stopPrank();

        vm.warp(block.timestamp + 1 days);
        _authorizeAutonomous(bytes32("d3"), address(usdc), 60e6, address(0), bytes32(0));
        vm.prank(executor);
        vault.executePayment(bytes32("d3"), AGENT, address(usdc), payTo, 60e6, address(0), "");
        assertEq(vault.spentToday(AGENT, address(usdc)), 60e6);
    }

    function test_pausedVaultBlocksExecution() public {
        _authorizeAutonomous(bytes32("pz"), address(usdc), 1e6, address(0), bytes32(0));
        vm.prank(pauser);
        vault.pause();
        vm.prank(executor);
        vm.expectRevert();
        vault.executePayment(bytes32("pz"), AGENT, address(usdc), payTo, 1e6, address(0), "");
    }

    function test_revokedAgentCannotExecute() public {
        _authorizeAutonomous(bytes32("rv"), address(usdc), 1e6, address(0), bytes32(0));
        vm.prank(pauser);
        vault.revokeAgent(AGENT);
        vm.prank(executor);
        vm.expectRevert(abi.encodeWithSelector(AegoraSpendVault.AgentRevokedLocally.selector, AGENT));
        vault.executePayment(bytes32("rv"), AGENT, address(usdc), payTo, 1e6, address(0), "");
    }

    function test_refundFromHookCreditsWithoutResettingSpent() public {
        bytes memory data = abi.encode(stranger, uint64(block.timestamp + 1 days), keccak256("t"));
        _authorizeAutonomous(bytes32("rf"), address(usdc), 30e6, address(hook), keccak256(data));
        vm.prank(executor);
        vault.executePayment(bytes32("rf"), AGENT, address(usdc), payTo, 30e6, address(hook), data);
        uint256 spentBefore = vault.spentToday(AGENT, address(usdc));

        vm.startPrank(address(hook));
        usdc.mint(address(hook), 30e6);
        usdc.approve(address(vault), 30e6);
        vault.refundFromHook(AGENT, address(usdc), 30e6);
        vm.stopPrank();

        assertEq(vault.spentToday(AGENT, address(usdc)), spentBefore);
        assertEq(vault.balanceOf(AGENT, address(usdc)), 2_000e6);
    }

    function test_refundFromNonHookReverts() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(AegoraSpendVault.CallerNotHook.selector, stranger));
        vault.refundFromHook(AGENT, address(usdc), 1);
    }

    function test_feeOnTransferHookCountsReceivedAmount() public {
        FeeOnTransferToken fot = new FeeOnTransferToken(10);
        vm.prank(admin);
        registry.setAssetAllowed(address(fot), true);
        vm.prank(registrar);
        registry.setAgentAssetLimits(AGENT, address(fot), HARD_LIMIT, AUTONOMOUS_LIMIT);
        fot.mint(funder, 1_000);
        vm.startPrank(funder);
        fot.approve(address(vault), type(uint256).max);
        vault.deposit(AGENT, address(fot), 500);
        vm.stopPrank();

        vm.prank(fundManager);
        vault.setDailyLimit(AGENT, address(fot), 1_000);

        bytes memory data = abi.encode(stranger, uint64(block.timestamp + 1 days), keccak256("t"));
        _authorizeAutonomous(bytes32("fot"), address(fot), 100, address(hook), keccak256(data));
        vm.prank(executor);
        vault.executePayment(bytes32("fot"), AGENT, address(fot), payTo, 100, address(hook), data);
        assertEq(hook.callCount(), 1);
        (,,,,, uint256 amount,) = hook.calls(0);
        assertEq(amount, 90);
    }
}
