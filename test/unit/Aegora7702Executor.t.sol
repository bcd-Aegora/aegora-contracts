// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AegoraTestBase} from "../helpers/AegoraTestBase.sol";
import {AegoraRegistry} from "../../src/AegoraRegistry.sol";
import {IAegoraRegistry} from "../../src/interfaces/IAegoraRegistry.sol";
import {Aegora7702Executor} from "../../src/accounts/Aegora7702Executor.sol";
import {AegoraSpendVault} from "../../src/AegoraSpendVault.sol";
import {MockERC20} from "../../script/mocks/MockERC20.sol";
import {MockTarget} from "../mocks/MockTarget.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract Aegora7702ExecutorTest is AegoraTestBase {
    Aegora7702Executor internal impl;
    Aegora7702Executor internal account; // the EOA with the executor code installed
    AegoraRegistry internal registry;
    MockERC20 internal usdc;
    MockTarget internal target;

    address internal owner;
    uint256 internal ownerKey = 0x0A11CE;
    address internal sessionKey = makeAddr("sessionKey");

    function setUp() public {
        owner = vm.addr(ownerKey);
        impl = new Aegora7702Executor();
        vm.etch(owner, address(impl).code);
        account = Aegora7702Executor(payable(owner));

        registry = new AegoraRegistry(admin);
        usdc = new MockERC20("Mock USDC", "mUSDC", 6);
        target = new MockTarget();
        vm.startPrank(admin);
        registry.grantRole(registry.REGISTRAR_ROLE(), registrar);
        registry.setAssetAllowed(address(usdc), true);
        vm.stopPrank();
        vm.prank(registrar);
        registry.registerAgent(WORKSPACE, AGENT, keccak256("meta"));
        vm.prank(registrar);
        registry.anchorPolicy(AGENT, POLICY_HASH, 1, 0);

        usdc.mint(owner, 1_000e6);
    }

    function _config(address t, bytes4 sel) internal view returns (Aegora7702Executor.SessionKeyConfig memory c) {
        c = Aegora7702Executor.SessionKeyConfig({
            agentId: AGENT,
            registry: address(registry),
            target: t,
            selector: sel,
            allowedRecipient: payTo,
            maxNativeValuePerCall: 1 ether,
            maxCumulativeNativeValue: 10 ether,
            maxTokenAmountPerCall: 100e6,
            maxCumulativeTokenAmount: 250e6,
            validAfter: uint64(block.timestamp),
            validUntil: uint64(block.timestamp + 1 days)
        });
    }

    function _installSessionKey(address t, bytes4 sel) internal {
        vm.prank(owner);
        account.setSessionKey(sessionKey, _config(t, sel));
    }

    function test_storageSlotMatchesErc7201Formula() public {
        bytes32 expected =
            keccak256(abi.encode(uint256(keccak256("aegora.storage.7702Executor.v1")) - 1)) & ~bytes32(uint256(0xff));
        vm.prank(owner);
        account.incrementSessionEpoch();
        vm.prank(owner);
        account.incrementSessionEpoch();
        assertEq(uint256(vm.load(owner, expected)), 2);
    }

    function test_sessionKeyCanCallAllowedTarget() public {
        _installSessionKey(address(usdc), IERC20.transfer.selector);
        vm.prank(sessionKey);
        account.execute(address(usdc), 0, abi.encodeCall(IERC20.transfer, (payTo, 5e6)));
        assertEq(usdc.balanceOf(payTo), 5e6);
    }

    function test_onlySelfCanSetSessionKey() public {
        vm.prank(stranger);
        vm.expectRevert(Aegora7702Executor.NotSelf.selector);
        account.setSessionKey(sessionKey, _config(address(target), MockTarget.bump.selector));
    }

    function test_wrongTargetReverts() public {
        _installSessionKey(address(usdc), IERC20.transfer.selector);
        vm.prank(sessionKey);
        vm.expectRevert(abi.encodeWithSelector(Aegora7702Executor.TargetNotAllowed.selector, stranger));
        account.execute(stranger, 0, abi.encodeCall(IERC20.transfer, (payTo, 1e6)));
    }

    function test_wrongSelectorReverts() public {
        _installSessionKey(address(usdc), IERC20.transfer.selector);
        vm.prank(sessionKey);
        vm.expectRevert(abi.encodeWithSelector(Aegora7702Executor.SelectorNotAllowed.selector, IERC20.approve.selector));
        account.execute(address(usdc), 0, abi.encodeCall(IERC20.approve, (payTo, 1e6)));
    }

    function test_erc20TransferRecipientAndCapsEnforced() public {
        _installSessionKey(address(usdc), IERC20.transfer.selector);
        vm.prank(sessionKey);
        vm.expectRevert(abi.encodeWithSelector(Aegora7702Executor.RecipientNotAllowed.selector, stranger));
        account.execute(address(usdc), 0, abi.encodeCall(IERC20.transfer, (stranger, 1e6)));

        vm.prank(sessionKey);
        vm.expectRevert(abi.encodeWithSelector(Aegora7702Executor.TokenAmountExceeded.selector, 101e6));
        account.execute(address(usdc), 0, abi.encodeCall(IERC20.transfer, (payTo, 101e6)));

        vm.startPrank(sessionKey);
        account.execute(address(usdc), 0, abi.encodeCall(IERC20.transfer, (payTo, 100e6)));
        account.execute(address(usdc), 0, abi.encodeCall(IERC20.transfer, (payTo, 100e6)));
        vm.expectRevert(abi.encodeWithSelector(Aegora7702Executor.CumulativeCapExceeded.selector, 300e6));
        account.execute(address(usdc), 0, abi.encodeCall(IERC20.transfer, (payTo, 100e6)));
        vm.stopPrank();
    }

    function test_erc20ApproveRecipientAndCapsEnforced() public {
        _installSessionKey(address(usdc), IERC20.approve.selector);
        vm.prank(sessionKey);
        vm.expectRevert(abi.encodeWithSelector(Aegora7702Executor.RecipientNotAllowed.selector, stranger));
        account.execute(address(usdc), 0, abi.encodeCall(IERC20.approve, (stranger, 1e6)));

        vm.prank(sessionKey);
        vm.expectRevert(abi.encodeWithSelector(Aegora7702Executor.TokenAmountExceeded.selector, 101e6));
        account.execute(address(usdc), 0, abi.encodeCall(IERC20.approve, (payTo, 101e6)));

        vm.startPrank(sessionKey);
        account.execute(address(usdc), 0, abi.encodeCall(IERC20.approve, (payTo, 100e6)));
        account.execute(address(usdc), 0, abi.encodeCall(IERC20.approve, (payTo, 100e6)));
        vm.expectRevert(abi.encodeWithSelector(Aegora7702Executor.CumulativeCapExceeded.selector, 300e6));
        account.execute(address(usdc), 0, abi.encodeCall(IERC20.approve, (payTo, 100e6)));
        vm.stopPrank();
    }

    function test_registryPauseKillSwitchStopsSessionKey() public {
        _installSessionKey(address(usdc), IERC20.transfer.selector);
        vm.prank(registrar);
        registry.setAgentStatus(AGENT, IAegoraRegistry.EntityStatus.Paused);
        vm.prank(sessionKey);
        vm.expectRevert(abi.encodeWithSelector(Aegora7702Executor.AgentNotActive.selector, AGENT));
        account.execute(address(usdc), 0, abi.encodeCall(IERC20.transfer, (payTo, 1e6)));
    }

    function test_epochWipeRevokesEverySessionKey() public {
        _installSessionKey(address(usdc), IERC20.transfer.selector);
        vm.prank(owner);
        account.incrementSessionEpoch();
        vm.prank(sessionKey);
        vm.expectRevert(abi.encodeWithSelector(Aegora7702Executor.SessionInactive.selector, sessionKey));
        account.execute(address(usdc), 0, abi.encodeCall(IERC20.transfer, (payTo, 1e6)));
    }

    function test_sessionOutsideWindowReverts() public {
        _installSessionKey(address(usdc), IERC20.transfer.selector);
        vm.warp(block.timestamp + 2 days);
        vm.prank(sessionKey);
        vm.expectRevert(abi.encodeWithSelector(Aegora7702Executor.SessionOutsideWindow.selector, sessionKey));
        account.execute(address(usdc), 0, abi.encodeCall(IERC20.transfer, (payTo, 1e6)));
    }

    function test_sessionKeyCannotBatch() public {
        // executeBatch is owner-only (gap 2). A session key calling it hits the self check.
        Aegora7702Executor.Call[] memory calls = new Aegora7702Executor.Call[](0);
        vm.prank(sessionKey);
        vm.expectRevert(Aegora7702Executor.NotSelf.selector);
        account.executeBatch(calls);
    }

    function test_ownerSelfCallExecutes() public {
        vm.prank(owner);
        account.execute(address(target), 0, abi.encodeWithSelector(MockTarget.bump.selector, 3));
        assertEq(target.counter(), 3);
    }

    function test_sessionKeyRequiresRegistry() public {
        Aegora7702Executor.SessionKeyConfig memory c = _config(address(target), MockTarget.bump.selector);
        c.registry = address(0);
        vm.prank(owner);
        vm.expectRevert(Aegora7702Executor.ZeroAddress.selector);
        account.setSessionKey(sessionKey, c);
    }

    function test_sessionKeyCannotTargetItself() public {
        vm.prank(owner);
        vm.expectRevert(Aegora7702Executor.InvalidKey.selector);
        account.setSessionKey(sessionKey, _config(address(account), MockTarget.bump.selector));
    }

    function test_sessionKeyRejectsTransferFrom() public {
        vm.prank(owner);
        vm.expectRevert(
            abi.encodeWithSelector(Aegora7702Executor.SelectorNotAllowed.selector, IERC20.transferFrom.selector)
        );
        account.setSessionKey(sessionKey, _config(address(usdc), IERC20.transferFrom.selector));
    }

    function test_sessionKeyRejectsUntrackedSelector() public {
        bytes4 increaseAllowanceSelector = bytes4(keccak256("increaseAllowance(address,uint256)"));
        vm.prank(owner);
        vm.expectRevert(
            abi.encodeWithSelector(Aegora7702Executor.SelectorNotAllowed.selector, increaseAllowanceSelector)
        );
        account.setSessionKey(sessionKey, _config(address(usdc), increaseAllowanceSelector));
    }

    function test_sessionKeyRejectsVaultExecutePaymentSelector() public {
        bytes4 selector = AegoraSpendVault.executePayment.selector;
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(Aegora7702Executor.SelectorNotAllowed.selector, selector));
        account.setSessionKey(sessionKey, _config(address(target), selector));
    }

    function test_legacyUnsupportedSelectorCannotSubstituteAgentId() public {
        bytes4 selector = AegoraSpendVault.executePayment.selector;
        _installSessionKey(address(usdc), IERC20.transfer.selector);

        // Emulate an unsupported selector stored by the earlier implementation.
        bytes32 selectorSlot = _sessionKeySelectorSlot(sessionKey);
        uint256 currentWord = uint256(vm.load(owner, selectorSlot));
        uint256 selectorMask = uint256(type(uint32).max) << 160;
        uint256 updatedWord = (currentWord & ~selectorMask) | (uint256(uint32(selector)) << 160);
        vm.store(owner, selectorSlot, bytes32(updatedWord));
        assertEq(account.getSessionKey(sessionKey).selector, selector);

        bytes memory callData = abi.encodeWithSelector(
            selector, bytes32(0), keccak256("agent:buyer-2"), address(usdc), payTo, 1e6, address(0), bytes("")
        );
        vm.prank(sessionKey);
        vm.expectRevert(abi.encodeWithSelector(Aegora7702Executor.SelectorNotAllowed.selector, selector));
        account.execute(address(usdc), 0, callData);
    }

    function test_tokenSessionRequiresRecipient() public {
        // A zero allowedRecipient would disable the recipient check for transfer and approve.
        Aegora7702Executor.SessionKeyConfig memory c = _config(address(usdc), IERC20.transfer.selector);
        c.allowedRecipient = address(0);
        vm.prank(owner);
        vm.expectRevert(Aegora7702Executor.ZeroAddress.selector);
        account.setSessionKey(sessionKey, c);
    }

    function test_revokedPolicyBlocksSessionKey() public {
        _installSessionKey(address(usdc), IERC20.transfer.selector);
        vm.prank(registrar);
        registry.revokePolicy(AGENT);
        vm.prank(sessionKey);
        vm.expectRevert(abi.encodeWithSelector(Aegora7702Executor.PolicyNotActive.selector, AGENT));
        account.execute(address(usdc), 0, abi.encodeCall(IERC20.transfer, (payTo, 1e6)));
    }

    function _nativeSessionConfig(uint256 perCall, uint256 cumulative)
        internal
        view
        returns (Aegora7702Executor.SessionKeyConfig memory c)
    {
        c = _config(address(target), bytes4(0));
        c.allowedRecipient = address(target);
        c.maxNativeValuePerCall = perCall;
        c.maxCumulativeNativeValue = cumulative;
    }

    function test_sessionNativeCumulativeCapAcrossCalls() public {
        vm.deal(owner, 10 ether);
        vm.prank(owner);
        account.setSessionKey(sessionKey, _nativeSessionConfig(1 ether, 2 ether));
        bytes memory data = bytes("");
        vm.startPrank(sessionKey);
        account.execute(address(target), 1 ether, data);
        account.execute(address(target), 1 ether, data);
        vm.expectRevert(abi.encodeWithSelector(Aegora7702Executor.CumulativeNativeExceeded.selector, 2 ether + 1));
        account.execute(address(target), 1, data);
        vm.stopPrank();
    }

    function test_sessionNativePerCallCap() public {
        vm.deal(owner, 10 ether);
        vm.prank(owner);
        account.setSessionKey(sessionKey, _nativeSessionConfig(1 ether, 2 ether));
        vm.prank(sessionKey);
        vm.expectRevert(abi.encodeWithSelector(Aegora7702Executor.NativeValueExceeded.selector, 1 ether + 1));
        account.execute(address(target), 1 ether + 1, bytes(""));
    }

    function test_nativeSessionRejectsCalldata() public {
        _installNativeSessionKey(address(target));
        vm.prank(sessionKey);
        vm.expectRevert(abi.encodeWithSelector(Aegora7702Executor.SelectorNotAllowed.selector, bytes4(0)));
        account.execute(address(target), 0, abi.encodePacked(bytes4(0)));
    }

    function test_sessionNativeCapRollsBackOnFailedCall() public {
        vm.deal(owner, 10 ether);
        RevertingNativeRecipient recipient = new RevertingNativeRecipient();
        Aegora7702Executor.SessionKeyConfig memory c = _nativeSessionConfig(1 ether, 5 ether);
        c.target = address(recipient);
        c.allowedRecipient = address(recipient);
        vm.prank(owner);
        account.setSessionKey(sessionKey, c);
        bytes memory reason = abi.encodeWithSignature("Error(string)", "MockTarget: fail");
        vm.prank(sessionKey);
        vm.expectRevert(abi.encodeWithSelector(Aegora7702Executor.CallFailed.selector, reason));
        account.execute(address(recipient), 1 ether, bytes(""));
        assertEq(account.getSessionKey(sessionKey).cumulativeNativeSpent, 0);
    }

    function test_sessionNativeCumulativeResetsOnReconfigure() public {
        vm.deal(owner, 10 ether);
        vm.prank(owner);
        account.setSessionKey(sessionKey, _nativeSessionConfig(1 ether, 2 ether));
        bytes memory data = bytes("");
        vm.startPrank(sessionKey);
        account.execute(address(target), 1 ether, data);
        account.execute(address(target), 1 ether, data);
        vm.expectRevert(abi.encodeWithSelector(Aegora7702Executor.CumulativeNativeExceeded.selector, 2 ether + 1));
        account.execute(address(target), 1, data);
        vm.stopPrank();

        vm.prank(owner);
        account.setSessionKey(sessionKey, _nativeSessionConfig(1 ether, 2 ether));
        assertEq(account.getSessionKey(sessionKey).cumulativeNativeSpent, 0);
        vm.prank(sessionKey);
        account.execute(address(target), 1 ether, data);
    }

    function test_sessionNativeCumulativeBelowPerCallRejected() public {
        Aegora7702Executor.SessionKeyConfig memory c = _nativeSessionConfig(1 ether, 0.5 ether);
        vm.prank(owner);
        vm.expectRevert(Aegora7702Executor.InvalidNativeCap.selector);
        account.setSessionKey(sessionKey, c);
    }

    function test_ownerNotCappedByCumulativeNative() public {
        vm.deal(owner, 10 ether);
        _installSessionKey(address(usdc), IERC20.transfer.selector);
        vm.prank(owner);
        account.execute(address(target), 5 ether, abi.encodeWithSelector(MockTarget.bump.selector, 1));
        assertEq(target.counter(), 1);
    }

    function test_sessionNativeCumulativeCapHoldsUnderReentrancy() public {
        vm.deal(owner, 10 ether);
        ReentrantNativeTarget reentrant = new ReentrantNativeTarget(account);

        Aegora7702Executor.SessionKeyConfig memory c = _nativeSessionConfig(1 ether, 1.5 ether);
        c.target = address(reentrant);
        c.allowedRecipient = address(reentrant);
        vm.prank(owner);
        account.setSessionKey(address(reentrant), c);

        // First call consumes 1 ether; inside reenter(), a second 1 ether call would reach 2 ether > 1.5 ether.
        // Because cumulativeNativeSpent is updated before the external call, the reentrant call must revert.
        reentrant.trigger(1 ether);
        assertTrue(reentrant.reentrantReverted());
        assertEq(account.getSessionKey(address(reentrant)).cumulativeNativeSpent, 1 ether);
    }

    function _installNativeSessionKey(address nativeRecipient) internal {
        Aegora7702Executor.SessionKeyConfig memory c = _nativeSessionConfig(1 ether, 2 ether);
        c.target = nativeRecipient;
        c.allowedRecipient = nativeRecipient;
        vm.prank(owner);
        account.setSessionKey(sessionKey, c);
    }

    function _sessionKeySelectorSlot(address key) internal pure returns (bytes32) {
        bytes32 namespaceSlot =
            keccak256(abi.encode(uint256(keccak256("aegora.storage.7702Executor.v1")) - 1)) & ~bytes32(uint256(0xff));
        bytes32 mappingSlot = keccak256(abi.encode(key, uint256(namespaceSlot) + 1));
        return bytes32(uint256(mappingSlot) + 3);
    }
}

contract ReentrantNativeTarget {
    Aegora7702Executor internal immutable ACCOUNT;
    bool public reentrantReverted;
    bool internal entered;

    constructor(Aegora7702Executor account_) {
        ACCOUNT = account_;
    }

    function trigger(uint256 value) external {
        ACCOUNT.execute(address(this), value, bytes(""));
    }

    receive() external payable {
        if (!entered) {
            entered = true;
            try ACCOUNT.execute(address(this), msg.value, bytes("")) {}
            catch (bytes memory reason) {
                bytes4 sel;
                assembly {
                    sel := mload(add(reason, 32))
                }
                if (sel == Aegora7702Executor.CumulativeNativeExceeded.selector) {
                    reentrantReverted = true;
                }
            }
        }
    }
}

contract RevertingNativeRecipient {
    receive() external payable {
        revert("MockTarget: fail");
    }
}
