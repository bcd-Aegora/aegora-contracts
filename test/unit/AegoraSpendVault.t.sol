// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AegoraTestBase} from "../helpers/AegoraTestBase.sol";
import {AegoraRegistry} from "../../src/AegoraRegistry.sol";
import {AegoraPaymentManager} from "../../src/AegoraPaymentManager.sol";
import {AegoraSpendVault} from "../../src/AegoraSpendVault.sol";
import {IAegoraRegistry} from "../../src/interfaces/IAegoraRegistry.sol";
import {MockERC20} from "../../script/mocks/MockERC20.sol";
import {FeeOnTransferToken} from "../mocks/FeeOnTransferToken.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";

contract AegoraSpendVaultDepositTest is AegoraTestBase {
    bytes32 internal constant OTHER_AGENT_LOCAL = keccak256("agent:other");

    AegoraRegistry internal registry;
    AegoraPaymentManager internal pm;
    AegoraSpendVault internal vault;
    MockERC20 internal usdc;
    address internal funder = makeAddr("funder");

    function setUp() public {
        registry = new AegoraRegistry(admin);
        pm = new AegoraPaymentManager(admin, address(registry));
        vault = new AegoraSpendVault(admin, address(registry), address(pm));
        usdc = new MockERC20("Mock USDC", "mUSDC", 6);

        vm.startPrank(admin);
        registry.grantRole(registry.REGISTRAR_ROLE(), registrar);
        registry.grantRole(registry.PAUSER_ROLE(), pauser);
        vault.grantRole(vault.EXECUTOR_ROLE(), executor);
        vault.grantRole(vault.FUND_MANAGER_ROLE(), fundManager);
        vault.grantRole(vault.PAUSER_ROLE(), pauser);
        registry.setAssetAllowed(address(usdc), true);
        vm.stopPrank();

        vm.prank(registrar);
        registry.registerAgent(WORKSPACE, AGENT, keccak256("meta"));

        usdc.mint(funder, 1_000_000e6);
        vm.prank(funder);
        usdc.approve(address(vault), type(uint256).max);
    }

    function test_deposit_creditsReceivedAmount() public {
        vm.prank(funder);
        vault.deposit(AGENT, address(usdc), 500e6);
        assertEq(vault.balanceOf(AGENT, address(usdc)), 500e6);
        assertEq(usdc.balanceOf(address(vault)), 500e6);
    }

    function test_deposit_feeOnTransferCreditsBalanceDelta() public {
        FeeOnTransferToken fot = new FeeOnTransferToken(10);
        vm.prank(admin);
        registry.setAssetAllowed(address(fot), true);
        fot.mint(funder, 1_000);
        vm.startPrank(funder);
        fot.approve(address(vault), type(uint256).max);
        vault.deposit(AGENT, address(fot), 100);
        vm.stopPrank();
        assertEq(vault.balanceOf(AGENT, address(fot)), 90);
    }

    function test_deposit_rejectsDisallowedAsset() public {
        MockERC20 other = new MockERC20("Other", "OTH", 18);
        other.mint(funder, 1);
        vm.startPrank(funder);
        other.approve(address(vault), 1);
        vm.expectRevert(abi.encodeWithSelector(AegoraSpendVault.AssetNotAllowed.selector, address(other)));
        vault.deposit(AGENT, address(other), 1);
        vm.stopPrank();
    }

    function test_deposit_rejectsUnknownAgent() public {
        vm.prank(funder);
        vm.expectRevert(abi.encodeWithSelector(AegoraSpendVault.UnknownAgent.selector, bytes32("nope")));
        vault.deposit(bytes32("nope"), address(usdc), 1);
    }

    function test_deposit_rejectsZeroAmount() public {
        vm.prank(funder);
        vm.expectRevert(AegoraSpendVault.ZeroAmount.selector);
        vault.deposit(AGENT, address(usdc), 0);
    }

    function test_deposit_blockedWhenPaused() public {
        vm.prank(pauser);
        vault.pause();
        vm.prank(funder);
        vm.expectRevert(abi.encodeWithSelector(Pausable.EnforcedPause.selector));
        vault.deposit(AGENT, address(usdc), 1);
    }

    function test_deposit_multiAssetBalancesAreIsolated() public {
        MockERC20 dai = new MockERC20("Mock DAI", "mDAI", 18);
        vm.prank(admin);
        registry.setAssetAllowed(address(dai), true);
        dai.mint(funder, 1_000e18);

        vm.prank(funder);
        vault.deposit(AGENT, address(usdc), 100e6);
        assertEq(vault.balanceOf(AGENT, address(usdc)), 100e6);

        vm.startPrank(funder);
        dai.approve(address(vault), type(uint256).max);
        vault.deposit(AGENT, address(dai), 50e18);
        vm.stopPrank();

        assertEq(vault.balanceOf(AGENT, address(dai)), 50e18);
        assertEq(vault.balanceOf(AGENT, address(usdc)), 100e6);
    }

    function test_setDailyLimit_isFundManagerOnly() public {
        bytes32 fundManagerRole = vault.FUND_MANAGER_ROLE();
        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, stranger, fundManagerRole)
        );
        vault.setDailyLimit(AGENT, address(usdc), 100e6);

        vm.prank(fundManager);
        vault.setDailyLimit(AGENT, address(usdc), 100e6);
        assertEq(vault.dailyLimitOf(AGENT, address(usdc)), 100e6);
    }

    function test_setDailyLimit_isPerAgentAndPerAsset() public {
        vm.prank(fundManager);
        vault.setDailyLimit(AGENT, address(usdc), 100e6);
        assertEq(vault.dailyLimitOf(AGENT, address(usdc)), 100e6);
        assertEq(vault.dailyLimitOf(OTHER_AGENT_LOCAL, address(usdc)), 0);
    }

    function test_withdraw_worksWhilePaused() public {
        vm.prank(funder);
        vault.deposit(AGENT, address(usdc), 300e6);
        vm.prank(pauser);
        vault.pause();
        vm.prank(fundManager);
        vault.withdraw(AGENT, address(usdc), payTo, 300e6);
        assertEq(usdc.balanceOf(payTo), 300e6);
        assertEq(vault.balanceOf(AGENT, address(usdc)), 0);
    }

    function test_withdraw_isFundManagerOnly() public {
        vm.prank(funder);
        vault.deposit(AGENT, address(usdc), 10e6);
        bytes32 fundManagerRole = vault.FUND_MANAGER_ROLE();
        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, stranger, fundManagerRole)
        );
        vault.withdraw(AGENT, address(usdc), payTo, 1);
    }

    function test_withdraw_rejectsOverBalance() public {
        vm.prank(funder);
        vault.deposit(AGENT, address(usdc), 1e6);
        vm.prank(fundManager);
        vm.expectRevert(
            abi.encodeWithSelector(AegoraSpendVault.InsufficientBalance.selector, AGENT, address(usdc), 2e6, 1e6)
        );
        vault.withdraw(AGENT, address(usdc), payTo, 2e6);
    }

    function test_revokeAgent_isNotPausedGated() public {
        vm.prank(pauser);
        vault.pause();
        vm.prank(pauser);
        vault.revokeAgent(AGENT);
        assertTrue(vault.isAgentRevokedLocally(AGENT));
    }

    function test_revokeAgent_twiceReverts() public {
        vm.startPrank(pauser);
        vault.revokeAgent(AGENT);
        vm.expectRevert(abi.encodeWithSelector(AegoraSpendVault.AlreadyRevokedLocally.selector, AGENT));
        vault.revokeAgent(AGENT);
        vm.stopPrank();
    }

    function test_revokedAgentCannotReceiveDeposits() public {
        vm.prank(pauser);
        vault.revokeAgent(AGENT);
        vm.prank(funder);
        vm.expectRevert(abi.encodeWithSelector(AegoraSpendVault.AgentRevokedLocally.selector, AGENT));
        vault.deposit(AGENT, address(usdc), 1);
    }

    function test_depositFromRegistryRevokedAgentReverts() public {
        vm.prank(registrar);
        registry.setAgentStatus(AGENT, IAegoraRegistry.EntityStatus.Revoked);
        vm.prank(funder);
        vm.expectRevert(abi.encodeWithSelector(AegoraSpendVault.AgentRevokedInRegistry.selector, AGENT));
        vault.deposit(AGENT, address(usdc), 1);
    }

    function test_withdrawCrossAgentIsolated() public {
        vm.prank(funder);
        vault.deposit(AGENT, address(usdc), 500e6);
        uint256 balanceBefore = vault.balanceOf(AGENT, address(usdc));
        vm.prank(fundManager);
        vm.expectRevert(
            abi.encodeWithSelector(
                AegoraSpendVault.InsufficientBalance.selector, OTHER_AGENT_LOCAL, address(usdc), 1, 0
            )
        );
        vault.withdraw(OTHER_AGENT_LOCAL, address(usdc), payTo, 1);
        assertEq(vault.balanceOf(AGENT, address(usdc)), balanceBefore);
    }

    function test_withdrawToZeroAddressReverts() public {
        vm.prank(funder);
        vault.deposit(AGENT, address(usdc), 10e6);
        vm.prank(fundManager);
        vm.expectRevert(AegoraSpendVault.ZeroAddress.selector);
        vault.withdraw(AGENT, address(usdc), address(0), 1);
    }

    // ------------------------------------------------------------ global asset deposit cap

    function test_assetDepositCap_blocksExcessAndAllowsUncapping() public {
        vm.prank(admin);
        vault.setAssetDepositCap(address(usdc), 100e6);
        assertEq(vault.assetDepositCapOf(address(usdc)), 100e6);

        vm.prank(funder);
        vault.deposit(AGENT, address(usdc), 100e6);

        vm.prank(funder);
        vm.expectRevert(
            abi.encodeWithSelector(AegoraSpendVault.AssetDepositCapExceeded.selector, address(usdc), 101e6, 100e6)
        );
        vault.deposit(AGENT, address(usdc), 1e6);

        // Uncap (0) allows further deposits.
        vm.prank(admin);
        vault.setAssetDepositCap(address(usdc), 0);
        vm.prank(funder);
        vault.deposit(AGENT, address(usdc), 50e6);
        assertEq(vault.balanceOf(AGENT, address(usdc)), 150e6);
    }

    function test_assetDepositCap_requiresAdminAndNonZeroAsset() public {
        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, stranger, bytes32(0))
        );
        vault.setAssetDepositCap(address(usdc), 100e6);

        vm.prank(admin);
        vm.expectRevert(AegoraSpendVault.ZeroAddress.selector);
        vault.setAssetDepositCap(address(0), 100e6);
    }

    function test_assetDepositCap_notGriefedByDirectTransfer() public {
        vm.prank(admin);
        vault.setAssetDepositCap(address(usdc), 100e6);

        // Attacker donates tokens directly to the vault, exceeding the TVL cap on raw balanceOf.
        usdc.mint(address(vault), 500e6);
        assertEq(vault.totalAccountedOf(address(usdc)), 0);

        // Legitimate deposit up to the cap still succeeds because the cap tracks accounted TVL.
        vm.prank(funder);
        vault.deposit(AGENT, address(usdc), 100e6);
        assertEq(vault.totalAccountedOf(address(usdc)), 100e6);
        assertEq(vault.balanceOf(AGENT, address(usdc)), 100e6);

        // Withdrawing frees accounted cap room.
        vm.prank(fundManager);
        vault.withdraw(AGENT, address(usdc), payTo, 40e6);
        assertEq(vault.totalAccountedOf(address(usdc)), 60e6);

        vm.prank(funder);
        vault.deposit(AGENT, address(usdc), 40e6);
        assertEq(vault.totalAccountedOf(address(usdc)), 100e6);
    }

    function test_deposit_rejectsZeroReceived() public {
        ZeroDepositToken zeroToken = new ZeroDepositToken();
        vm.prank(admin);
        registry.setAssetAllowed(address(zeroToken), true);

        vm.prank(funder);
        vm.expectRevert(AegoraSpendVault.ZeroReceived.selector);
        vault.deposit(AGENT, address(zeroToken), 100);
    }
}

contract ZeroDepositToken {
    function balanceOf(address) external pure returns (uint256) {
        return 0;
    }

    function transferFrom(address, address, uint256) external pure returns (bool) {
        return true;
    }
}
