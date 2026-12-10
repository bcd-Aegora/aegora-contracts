// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AegoraTestBase} from "../helpers/AegoraTestBase.sol";
import {AegoraEvidenceRegistry} from "../../src/AegoraEvidenceRegistry.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";

contract AegoraEvidenceRegistryTest is AegoraTestBase {
    AegoraEvidenceRegistry internal evidence;

    bytes32 internal constant PAY_1 = keccak256("pay:1");
    bytes32 internal constant PAY_2 = keccak256("pay:2");
    bytes32 internal constant RCPT_1 = keccak256("receipt:1");
    bytes32 internal constant RCPT_2 = keccak256("receipt:2");
    bytes32 internal constant BATCH = keccak256("batch:1");

    function setUp() public {
        evidence = new AegoraEvidenceRegistry(admin);
        vm.startPrank(admin);
        evidence.grantRole(evidence.EVIDENCE_ANCHOR_ROLE(), evidenceAnchor);
        evidence.grantRole(evidence.PAUSER_ROLE(), pauser);
        vm.stopPrank();
    }

    function _pairHash(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }

    function test_anchorReceipt_isIdempotentlyRejected() public {
        vm.startPrank(evidenceAnchor);
        evidence.anchorReceipt(PAY_1, RCPT_1);
        vm.expectRevert(abi.encodeWithSelector(AegoraEvidenceRegistry.ReceiptAlreadyAnchored.selector, PAY_1));
        evidence.anchorReceipt(PAY_1, RCPT_2);
        vm.stopPrank();
    }

    function test_anchorReceipt_rejectsDuplicateReceiptHash() public {
        vm.startPrank(evidenceAnchor);
        evidence.anchorReceipt(PAY_1, RCPT_1);
        vm.expectRevert(abi.encodeWithSelector(AegoraEvidenceRegistry.ReceiptHashAlreadyUsed.selector, RCPT_1));
        evidence.anchorReceipt(PAY_2, RCPT_1);
        vm.stopPrank();
    }

    function test_anchorReceipt_requiresRole() public {
        bytes32 anchorRole = evidence.EVIDENCE_ANCHOR_ROLE();
        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, stranger, anchorRole)
        );
        evidence.anchorReceipt(PAY_1, RCPT_1);
    }

    function test_verifyReceiptProof_acceptsValidTwoLeafBatch() public {
        bytes32 leaf1 = evidence.computeReceiptLeaf(PAY_1, RCPT_1);
        bytes32 leaf2 = evidence.computeReceiptLeaf(PAY_2, RCPT_2);
        bytes32 root = _pairHash(leaf1, leaf2);
        vm.prank(evidenceAnchor);
        evidence.anchorReceiptBatch(BATCH, WORKSPACE, root, 2, keccak256("manifest"));

        bytes32[] memory proof = new bytes32[](1);
        proof[0] = leaf2;
        assertTrue(evidence.verifyReceiptProof(BATCH, PAY_1, RCPT_1, proof));
    }

    function test_verifyReceiptProof_rejectsTamperedReceiptHash() public {
        bytes32 leaf1 = evidence.computeReceiptLeaf(PAY_1, RCPT_1);
        bytes32 leaf2 = evidence.computeReceiptLeaf(PAY_2, RCPT_2);
        vm.prank(evidenceAnchor);
        evidence.anchorReceiptBatch(BATCH, WORKSPACE, _pairHash(leaf1, leaf2), 2, keccak256("manifest"));

        bytes32[] memory proof = new bytes32[](1);
        proof[0] = leaf2;
        assertFalse(evidence.verifyReceiptProof(BATCH, PAY_1, RCPT_2, proof));
    }

    function test_verifyReceiptProof_returnsFalseForUnknownBatch() public {
        bytes32[] memory proof = new bytes32[](0);
        assertFalse(evidence.verifyReceiptProof(keccak256("nope"), PAY_1, RCPT_1, proof));
    }

    function test_verifyReceiptProof_rejectsWrongProof() public {
        bytes32 leaf1 = evidence.computeReceiptLeaf(PAY_1, RCPT_1);
        bytes32 leaf2 = evidence.computeReceiptLeaf(PAY_2, RCPT_2);
        vm.prank(evidenceAnchor);
        evidence.anchorReceiptBatch(BATCH, WORKSPACE, _pairHash(leaf1, leaf2), 2, keccak256("manifest"));

        bytes32[] memory wrong = new bytes32[](1);
        wrong[0] = keccak256("not-a-sibling");
        assertFalse(evidence.verifyReceiptProof(BATCH, PAY_1, RCPT_1, wrong));
    }

    function test_verifyReceiptProof_rejectsSecondPreimageOfInternalNode() public {
        // The root is keccak of the two sorted leaves. Attacker feeds the 64-byte internal-node preimage
        // as a (paymentId, receiptHash) pair and tries to prove it as a leaf with an empty proof.
        bytes32 leaf1 = evidence.computeReceiptLeaf(PAY_1, RCPT_1);
        bytes32 leaf2 = evidence.computeReceiptLeaf(PAY_2, RCPT_2);
        bytes32 root = _pairHash(leaf1, leaf2);
        vm.prank(evidenceAnchor);
        evidence.anchorReceiptBatch(BATCH, WORKSPACE, root, 2, keccak256("manifest"));

        (bytes32 lo, bytes32 hi) = leaf1 < leaf2 ? (leaf1, leaf2) : (leaf2, leaf1);
        bytes32[] memory empty = new bytes32[](0);
        assertFalse(evidence.verifyReceiptProof(BATCH, lo, hi, empty));
    }

    function test_pause_blocksAnchoring() public {
        vm.prank(pauser);
        evidence.pause();
        vm.prank(evidenceAnchor);
        vm.expectRevert(abi.encodeWithSelector(Pausable.EnforcedPause.selector));
        evidence.anchorReceipt(PAY_1, RCPT_1);
    }

    function test_pause_blocksBatchAnchoring() public {
        bytes32 leaf1 = evidence.computeReceiptLeaf(PAY_1, RCPT_1);
        bytes32 leaf2 = evidence.computeReceiptLeaf(PAY_2, RCPT_2);
        bytes32 root = _pairHash(leaf1, leaf2);
        vm.prank(pauser);
        evidence.pause();
        vm.prank(evidenceAnchor);
        vm.expectRevert(abi.encodeWithSelector(Pausable.EnforcedPause.selector));
        evidence.anchorReceiptBatch(BATCH, WORKSPACE, root, 2, keccak256("manifest"));
    }
}
