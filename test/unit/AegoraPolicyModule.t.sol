// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AegoraTestBase} from "../helpers/AegoraTestBase.sol";
import {AegoraRegistry} from "../../src/AegoraRegistry.sol";
import {AegoraPaymentManager} from "../../src/AegoraPaymentManager.sol";
import {AegoraSpendVault} from "../../src/AegoraSpendVault.sol";
import {AegoraPolicyModule} from "../../src/modules/AegoraPolicyModule.sol";
import {IAegoraRegistry} from "../../src/interfaces/IAegoraRegistry.sol";
import {MockERC20} from "../../script/mocks/MockERC20.sol";
import {DrainingToken} from "../mocks/DrainingToken.sol";
import {MockSmartAccount} from "../mocks/MockSmartAccount.sol";
import {MockTarget} from "../mocks/MockTarget.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract AegoraPolicyModuleTest is AegoraTestBase {
    AegoraRegistry internal registry;
    AegoraPaymentManager internal pm;
    AegoraSpendVault internal vault;
    AegoraPolicyModule internal module;
    MockERC20 internal usdc;
    MockSmartAccount internal account;
    MockTarget internal other;
    address internal accountOwner = makeAddr("accountOwner");

    uint256 internal constant HARD = 1_000e6;
    uint256 internal constant AUTONOMOUS = 100e6;

    function setUp() public {
        registry = new AegoraRegistry(admin);
        pm = new AegoraPaymentManager(admin, address(registry));
        vault = new AegoraSpendVault(admin, address(registry), address(pm));
        module = new AegoraPolicyModule();
        usdc = new MockERC20("Mock USDC", "mUSDC", 6);
        other = new MockTarget();

        vm.startPrank(admin);
        registry.grantRole(registry.REGISTRAR_ROLE(), registrar);
        registry.setAssetAllowed(address(usdc), true);
        vm.stopPrank();
        vm.startPrank(registrar);
        registry.registerAgent(WORKSPACE, AGENT, keccak256("meta"));
        registry.setAgentAssetLimits(AGENT, address(usdc), HARD, AUTONOMOUS);
        registry.anchorPolicy(AGENT, POLICY_HASH, 1, 0);
        vm.stopPrank();

        account = new MockSmartAccount(accountOwner);
        usdc.mint(address(account), 10_000e6);
        vm.prank(accountOwner);
        account.installHook(address(module), abi.encode(AGENT, address(registry), address(vault), false));
        vm.prank(address(account));
        module.setDailyLimit(address(usdc), 500e6);
    }

    function _transferExec(address to, uint256 amount) internal view returns (bytes memory) {
        return abi.encodePacked(address(usdc), uint256(0), abi.encodeCall(IERC20.transfer, (to, amount)));
    }

    function _approveExec(address spender, uint256 amount) internal view returns (bytes memory) {
        return abi.encodePacked(address(usdc), uint256(0), abi.encodeCall(IERC20.approve, (spender, amount)));
    }

    function _exec(bytes memory exec) internal returns (bytes memory) {
        vm.prank(accountOwner);
        return account.execute(bytes32(0), exec);
    }

    function _reinstall(MockSmartAccount acct, address owner) internal {
        vm.prank(address(acct));
        module.onUninstall("");
        vm.prank(owner);
        acct.installHook(address(module), abi.encode(AGENT, address(registry), address(vault), false));
    }

    function _installVaultOnlyAccount() internal returns (MockSmartAccount vaultOnly, address owner) {
        owner = makeAddr("vaultOnlyOwner");
        vaultOnly = new MockSmartAccount(owner);
        usdc.mint(address(vaultOnly), 10_000e6);
        vm.prank(owner);
        vaultOnly.installHook(address(module), abi.encode(AGENT, address(registry), address(vault), true));
        vm.prank(address(vaultOnly));
        module.setDailyLimit(address(usdc), 500e6);
    }

    function test_onInstall_setsConfigAndModuleType() public view {
        assertTrue(module.isInitialized(address(account)));
        assertEq(module.isModuleType(4), true);
        assertEq(module.isModuleType(1), false);
    }

    function test_autonomousTransferWithinCapsSucceeds() public {
        _exec(_transferExec(payTo, 50e6));
        assertEq(usdc.balanceOf(payTo), 50e6);
        assertEq(module.dailySpentOf(address(account), address(usdc)), 50e6);
    }

    function test_transferAboveAutonomousLimitReverts() public {
        bytes memory exec = _transferExec(payTo, AUTONOMOUS + 1);
        vm.prank(accountOwner);
        vm.expectRevert(
            abi.encodeWithSelector(AegoraPolicyModule.AboveAutonomousLimit.selector, AUTONOMOUS + 1, AUTONOMOUS)
        );
        account.execute(bytes32(0), exec);
    }

    function test_infiniteApproveToNonVaultRevertsAboveAutonomous() public {
        bytes memory exec = _approveExec(stranger, type(uint256).max);
        vm.prank(accountOwner);
        vm.expectRevert(
            abi.encodeWithSelector(AegoraPolicyModule.AboveAutonomousLimit.selector, type(uint256).max, AUTONOMOUS)
        );
        account.execute(bytes32(0), exec);
    }

    function test_accountDailyCapEnforced() public {
        vm.prank(address(account));
        module.setDailyLimit(address(usdc), 120e6);
        _exec(_transferExec(payTo, 100e6));
        bytes memory exec = _transferExec(payTo, 30e6);
        vm.prank(accountOwner);
        vm.expectRevert(abi.encodeWithSelector(AegoraPolicyModule.AccountDailyCapExceeded.selector, 30e6, 20e6));
        account.execute(bytes32(0), exec);
    }

    function test_approveToVaultIsCappedByHardLimitNotAutonomous() public {
        bytes memory exec = _approveExec(address(vault), 500e6);
        _exec(exec);
        assertEq(usdc.allowance(address(account), address(vault)), 500e6);
        assertEq(module.dailySpentOf(address(account), address(usdc)), 0);
    }

    function test_approveToVaultAboveHardLimitReverts() public {
        bytes memory exec = _approveExec(address(vault), HARD + 1);
        vm.prank(accountOwner);
        vm.expectRevert(abi.encodeWithSelector(AegoraPolicyModule.AboveHardLimit.selector, HARD + 1, HARD));
        account.execute(bytes32(0), exec);
    }

    function test_depositToOwnAgentCountsAgainstDailyCap() public {
        _exec(_approveExec(address(vault), 200e6));
        bytes memory deposit = abi.encodePacked(
            address(vault), uint256(0), abi.encodeCall(AegoraSpendVault.deposit, (AGENT, address(usdc), 200e6))
        );
        _exec(deposit);
        assertEq(vault.balanceOf(AGENT, address(usdc)), 200e6);
        assertEq(module.dailySpentOf(address(account), address(usdc)), 200e6);
    }

    function test_depositForAnotherAgentReverts() public {
        bytes memory deposit = abi.encodePacked(
            address(vault), uint256(0), abi.encodeCall(AegoraSpendVault.deposit, (OTHER_WORKSPACE, address(usdc), 1e6))
        );
        vm.prank(accountOwner);
        vm.expectRevert(AegoraPolicyModule.AgentMismatch.selector);
        account.execute(bytes32(0), deposit);
    }

    function test_nonSingleCallModeReverts() public {
        bytes32 batchMode = bytes32(uint256(0x01) << 248);
        bytes memory exec = _transferExec(payTo, 1e6);
        vm.prank(accountOwner);
        vm.expectRevert(AegoraPolicyModule.ModeNotSupported.selector);
        account.execute(batchMode, exec);
    }

    function test_tryModeReverts() public {
        bytes32 tryMode = bytes32(uint256(0x01) << 240);
        bytes memory exec = _transferExec(payTo, 1e6);
        vm.prank(accountOwner);
        vm.expectRevert(AegoraPolicyModule.ModeNotSupported.selector);
        account.execute(tryMode, exec);
    }

    function test_nonAllowlistedTargetReverts() public {
        bytes memory exec = abi.encodePacked(address(other), uint256(0), abi.encodeCall(MockTarget.bump, (1)));
        vm.prank(accountOwner);
        vm.expectRevert(abi.encodeWithSelector(AegoraPolicyModule.TargetNotAllowed.selector, address(other)));
        account.execute(bytes32(0), exec);
    }

    function test_nativeValueRejected() public {
        bytes memory exec = abi.encodePacked(payTo, uint256(1 wei), bytes(""));
        vm.prank(accountOwner);
        vm.expectRevert(AegoraPolicyModule.NativeValueNotAllowed.selector);
        account.execute(bytes32(0), exec);
    }

    function test_pausedAgentBlocksAccount() public {
        vm.prank(registrar);
        registry.setAgentStatus(AGENT, IAegoraRegistry.EntityStatus.Paused);
        bytes memory exec = _transferExec(payTo, 1e6);
        vm.prank(accountOwner);
        vm.expectRevert(abi.encodeWithSelector(AegoraPolicyModule.AgentNotActive.selector, AGENT));
        account.execute(bytes32(0), exec);
    }

    function test_expiredPolicyBlocksAccount() public {
        vm.prank(registrar);
        registry.setPolicyExpiry(AGENT, uint64(block.timestamp + 1 days));
        vm.warp(block.timestamp + 2 days);
        bytes memory exec = _transferExec(payTo, 1e6);
        vm.prank(accountOwner);
        vm.expectRevert(abi.encodeWithSelector(AegoraPolicyModule.PolicyNotActive.selector, AGENT));
        account.execute(bytes32(0), exec);
    }

    function test_postCheckCatchesNestedBalanceDrain() public {
        bytes memory fakeHookData = abi.encode(true, address(usdc), uint256(10_005e6), uint256(1e6));
        vm.prank(address(account));
        vm.expectRevert(
            abi.encodeWithSelector(AegoraPolicyModule.BalanceDrainDetected.selector, 10_005e6, 10_000e6, 1e6)
        );
        module.postCheck(fakeHookData);
    }

    function test_enforceVaultOnlyBlocksDirectTransfer() public {
        (MockSmartAccount vaultOnly, address owner) = _installVaultOnlyAccount();
        bytes memory exec = _transferExec(payTo, 1e6);
        vm.prank(owner);
        vm.expectRevert(AegoraPolicyModule.VaultOnlyEnforced.selector);
        vaultOnly.execute(bytes32(0), exec);
    }

    function test_enforceVaultOnlyBlocksNonVaultApprove() public {
        (MockSmartAccount vaultOnly, address owner) = _installVaultOnlyAccount();
        bytes memory exec = _approveExec(stranger, 1e6);
        vm.prank(owner);
        vm.expectRevert(AegoraPolicyModule.VaultOnlyEnforced.selector);
        vaultOnly.execute(bytes32(0), exec);
    }

    function test_enforceVaultOnlyAllowsVaultApproval() public {
        (MockSmartAccount vaultOnly, address owner) = _installVaultOnlyAccount();
        bytes memory exec = _approveExec(address(vault), HARD);
        vm.prank(owner);
        vaultOnly.execute(bytes32(0), exec);
        assertEq(usdc.allowance(address(vaultOnly), address(vault)), HARD);
        assertEq(module.dailySpentOf(address(vaultOnly), address(usdc)), 0);
    }

    function test_onUninstallClearsInitialization() public {
        vm.prank(address(account));
        module.onUninstall("");
        assertFalse(module.isInitialized(address(account)));
    }

    function test_onInstallRejectsDoubleInstall() public {
        vm.prank(address(account));
        vm.expectRevert(abi.encodeWithSelector(AegoraPolicyModule.AlreadyInitialized.selector, address(account)));
        module.onInstall(abi.encode(AGENT, address(registry), address(vault), false));
    }

    function test_transferFromIsNotAllowed() public {
        bytes memory exec = abi.encodePacked(
            address(usdc), uint256(0), abi.encodeWithSelector(IERC20.transferFrom.selector, payTo, stranger, 1e6)
        );
        vm.prank(accountOwner);
        vm.expectRevert(abi.encodeWithSelector(AegoraPolicyModule.TargetNotAllowed.selector, address(usdc)));
        account.execute(bytes32(0), exec);
    }

    function test_increaseAllowanceIsNotAllowed() public {
        bytes4 increaseAllowanceSel = bytes4(keccak256("increaseAllowance(address,uint256)"));
        bytes memory exec =
            abi.encodePacked(address(usdc), uint256(0), abi.encodeWithSelector(increaseAllowanceSel, stranger, 1e6));
        vm.prank(accountOwner);
        vm.expectRevert(abi.encodeWithSelector(AegoraPolicyModule.TargetNotAllowed.selector, address(usdc)));
        account.execute(bytes32(0), exec);
    }

    function test_reinstallDoesNotInheritDailyLimit() public {
        uint256 priorLimit = 500e6;
        assertEq(module.dailyLimitOf(address(account), address(usdc)), priorLimit);

        _reinstall(account, accountOwner);

        assertEq(module.dailyLimitOf(address(account), address(usdc)), 0);

        bytes memory exec = _transferExec(payTo, 50e6);
        vm.prank(accountOwner);
        vm.expectRevert(abi.encodeWithSelector(AegoraPolicyModule.AccountDailyCapExceeded.selector, 50e6, 0));
        account.execute(bytes32(0), exec);
    }

    function test_reinstallResetsDailySpend() public {
        uint256 limit = 100e6;
        uint256 spent = 50e6;

        vm.prank(address(account));
        module.setDailyLimit(address(usdc), limit);
        _exec(_transferExec(payTo, spent));
        assertEq(module.dailySpentOf(address(account), address(usdc)), spent);

        _reinstall(account, accountOwner);

        vm.prank(address(account));
        module.setDailyLimit(address(usdc), limit);
        assertEq(module.dailySpentOf(address(account), address(usdc)), 0);

        _exec(_transferExec(payTo, limit));
        assertEq(module.dailySpentOf(address(account), address(usdc)), limit);
    }

    function test_reinstallEpochIsolatesAccounts() public {
        address owner2 = makeAddr("accountOwner2");
        MockSmartAccount account2 = new MockSmartAccount(owner2);
        usdc.mint(address(account2), 10_000e6);
        vm.prank(owner2);
        account2.installHook(address(module), abi.encode(AGENT, address(registry), address(vault), false));
        vm.prank(address(account2));
        module.setDailyLimit(address(usdc), 300e6);
        vm.prank(owner2);
        account2.execute(bytes32(0), _transferExec(payTo, 80e6));

        assertEq(module.dailyLimitOf(address(account), address(usdc)), 500e6);
        assertEq(module.dailySpentOf(address(account), address(usdc)), 0);
        assertEq(module.dailyLimitOf(address(account2), address(usdc)), 300e6);
        assertEq(module.dailySpentOf(address(account2), address(usdc)), 80e6);

        _reinstall(account, accountOwner);

        assertEq(module.dailyLimitOf(address(account), address(usdc)), 0);
        assertEq(module.dailySpentOf(address(account), address(usdc)), 0);
        assertEq(module.dailyLimitOf(address(account2), address(usdc)), 300e6);
        assertEq(module.dailySpentOf(address(account2), address(usdc)), 80e6);
    }

    function test_nestedDrainCaughtEndToEnd() public {
        uint256 extra = 5e6;
        address drainer = makeAddr("drainer");
        DrainingToken token = new DrainingToken("Drain", "DRN", 6, drainer, extra);

        vm.prank(admin);
        registry.setAssetAllowed(address(token), true);
        vm.prank(registrar);
        registry.setAgentAssetLimits(AGENT, address(token), HARD, AUTONOMOUS);

        MockSmartAccount drainAccount = new MockSmartAccount(makeAddr("drainAccountOwner"));
        token.mint(address(drainAccount), 1_000e6);
        vm.prank(drainAccount.owner());
        drainAccount.installHook(address(module), abi.encode(AGENT, address(registry), address(vault), false));
        vm.prank(address(drainAccount));
        module.setDailyLimit(address(token), 500e6);

        uint256 balanceBefore = token.balanceOf(address(drainAccount));
        uint256 transferAmount = 50e6;
        bytes memory exec =
            abi.encodePacked(address(token), uint256(0), abi.encodeCall(IERC20.transfer, (payTo, transferAmount)));
        vm.prank(drainAccount.owner());
        vm.expectRevert(
            abi.encodeWithSelector(
                AegoraPolicyModule.BalanceDrainDetected.selector,
                balanceBefore,
                balanceBefore - transferAmount - extra,
                transferAmount
            )
        );
        drainAccount.execute(bytes32(0), exec);
    }
}
