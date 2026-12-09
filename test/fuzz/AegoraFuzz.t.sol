// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {ProtocolFixture} from "../helpers/ProtocolFixture.sol";
import {AegoraEvidenceRegistry} from "../../src/AegoraEvidenceRegistry.sol";
import {AegoraPaymentManager} from "../../src/AegoraPaymentManager.sol";
import {AegoraSpendVault} from "../../src/AegoraSpendVault.sol";
import {IAegoraPaymentManager} from "../../src/interfaces/IAegoraPaymentManager.sol";
import {FeeOnTransferToken} from "../mocks/FeeOnTransferToken.sol";

contract AegoraFuzzTest is ProtocolFixture {
    function setUp() public {
        _deployCore();
        usdc.mint(address(this), 1e30);
        usdc.approve(address(vault), type(uint256).max);
    }

    /// @dev Autonomous path: payments at or below the autonomous limit succeed without signatures.
    function testFuzz_autonomousPaymentsNeedNoApprovals(uint128 rawAmount) public {
        uint256 amount = bound(uint256(rawAmount), 1, AUTONOMOUS_LIMIT);
        bytes32 id = keccak256(abi.encode("auto", rawAmount));
        _authorizeAutonomous(id, address(usdc), amount, address(0), bytes32(0));
        assertEq(uint8(pm.getAuthorization(id).status), uint8(IAegoraPaymentManager.AuthStatus.Authorized));
    }

    /// @dev Above the autonomous limit, an unsigned authorization must always revert.
    function testFuzz_aboveAutonomousAlwaysRequiresApprovals(uint128 rawAmount) public {
        uint256 amount = bound(uint256(rawAmount), AUTONOMOUS_LIMIT + 1, HARD_LIMIT);
        bytes32 id = keccak256(abi.encode("gate", rawAmount));
        bytes[] memory none = new bytes[](0);
        vm.prank(authorizer);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.ApprovalsRequired.selector, uint256(2), uint256(0)));
        pm.authorize(_params(id, address(usdc), amount, address(0), bytes32(0)), none);
    }

    /// @dev A signature over one amount must never authorize a different amount.
    function testFuzz_signatureBindsAmount(uint128 rawA, uint128 rawB) public {
        uint256 a = bound(uint256(rawA), AUTONOMOUS_LIMIT + 1, HARD_LIMIT);
        uint256 b = bound(uint256(rawB), AUTONOMOUS_LIMIT + 1, HARD_LIMIT);
        vm.assume(a != b);
        bytes32 id = keccak256(abi.encode("bind", rawA, rawB));
        IAegoraPaymentManager.AuthorizationParams memory pa = _params(id, address(usdc), a, address(0), bytes32(0));
        uint256[] memory keys = new uint256[](2);
        keys[0] = APPROVER_A_KEY;
        keys[1] = APPROVER_B_KEY;
        bytes[] memory sigs = _sortedApprovals(keys, pm.hashPaymentApproval(pa));
        IAegoraPaymentManager.AuthorizationParams memory pb = _params(id, address(usdc), b, address(0), bytes32(0));
        address badSigner = ECDSA.recover(pm.hashPaymentApproval(pb), sigs[0]);
        vm.prank(authorizer);
        vm.expectRevert(abi.encodeWithSelector(AegoraPaymentManager.NotWorkspaceApprover.selector, badSigner));
        pm.authorize(pb, sigs);
    }

    /// @dev Daily cap: cumulative spend in one day never exceeds the cap, regardless of order.
    function testFuzz_dailyCapNeverExceeded(uint64 rawCap, uint64 rawA, uint64 rawB) public {
        uint256 cap = bound(uint256(rawCap), 1, 500e6);
        vm.prank(fundManager);
        vault.setDailyLimit(AGENT, address(usdc), cap);
        uint256 a = bound(uint256(rawA), 1, AUTONOMOUS_LIMIT);
        uint256 b = bound(uint256(rawB), 1, AUTONOMOUS_LIMIT);
        vault.deposit(AGENT, address(usdc), a + b);

        bytes32 id1 = keccak256(abi.encode("c1", rawA, rawB));
        bytes32 id2 = keccak256(abi.encode("c2", rawA, rawB));
        _authorizeAutonomous(id1, address(usdc), a, address(0), bytes32(0));
        _authorizeAutonomous(id2, address(usdc), b, address(0), bytes32(0));

        vm.prank(executor);
        try vault.executePayment(id1, AGENT, address(usdc), payTo, a, address(0), "") {} catch {}

        uint256 spentAfterFirst = vault.spentToday(AGENT, address(usdc));
        if (spentAfterFirst + b > cap) {
            uint256 remaining = cap > spentAfterFirst ? cap - spentAfterFirst : 0;
            vm.prank(executor);
            vm.expectRevert(
                abi.encodeWithSelector(AegoraSpendVault.DailyLimitExceeded.selector, AGENT, address(usdc), b, remaining)
            );
            vault.executePayment(id2, AGENT, address(usdc), payTo, b, address(0), "");
        } else {
            vm.prank(executor);
            try vault.executePayment(id2, AGENT, address(usdc), payTo, b, address(0), "") {} catch {}
        }

        assertLe(vault.spentToday(AGENT, address(usdc)), cap);
    }

    /// @dev Deposits credit the balance delta, never the requested amount, for a fee-on-transfer token.
    function testFuzz_feeOnTransferDepositCreditsDelta(uint64 rawAmount, uint8 rawFee) public {
        uint256 fee = bound(uint256(rawFee), 0, 50);
        FeeOnTransferToken fot = new FeeOnTransferToken(fee);
        vm.prank(admin);
        registry.setAssetAllowed(address(fot), true);
        uint256 amount = bound(uint256(rawAmount), 100, 1e9);
        fot.mint(address(this), amount);
        fot.approve(address(vault), type(uint256).max);
        vault.deposit(AGENT, address(fot), amount);
        uint256 expected = amount > fee ? amount - fee : amount;
        assertEq(vault.balanceOf(AGENT, address(fot)), expected);
    }

    /// @dev Evidence: a receipt proof verifies for its leaf and fails for any tampered receipt hash.
    function testFuzz_receiptProofRejectsTampering(bytes32 p1, bytes32 r1, bytes32 p2, bytes32 r2, bytes32 tamper)
        public
    {
        vm.assume(p1 != p2 && r1 != r2 && r1 != tamper && tamper != bytes32(0));
        AegoraEvidenceRegistry ev = new AegoraEvidenceRegistry(admin);
        vm.startPrank(admin);
        ev.grantRole(ev.EVIDENCE_ANCHOR_ROLE(), evidenceAnchor);
        vm.stopPrank();

        bytes32 l1 = ev.computeReceiptLeaf(p1, r1);
        bytes32 l2 = ev.computeReceiptLeaf(p2, r2);
        bytes32 root = l1 < l2 ? keccak256(abi.encodePacked(l1, l2)) : keccak256(abi.encodePacked(l2, l1));
        vm.assume(root != bytes32(0));
        vm.prank(evidenceAnchor);
        ev.anchorReceiptBatch(keccak256("b"), WORKSPACE, root, 2, bytes32(0));

        bytes32[] memory proof = new bytes32[](1);
        proof[0] = l2;
        assertTrue(ev.verifyReceiptProof(keccak256("b"), p1, r1, proof));
        assertFalse(ev.verifyReceiptProof(keccak256("b"), p1, tamper, proof));
    }
}
