// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";

/// @notice Tamper-evident receipt commitments: single keyed receipts and Merkle batch roots (spec §4.2).
contract AegoraEvidenceRegistry is AccessControl, Pausable {
    bytes32 public constant EVIDENCE_ANCHOR_ROLE = keccak256("EVIDENCE_ANCHOR_ROLE");
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");

    error ZeroAddress();
    error ZeroId();
    error ZeroHash();
    error ZeroLeafCount();
    error ReceiptAlreadyAnchored(bytes32 paymentId);
    error ReceiptHashAlreadyUsed(bytes32 receiptHash);
    error BatchAlreadyAnchored(bytes32 batchId);

    struct Receipt {
        bytes32 receiptHash;
        uint64 anchoredAt;
        address anchoredBy;
    }

    struct ReceiptBatch {
        bytes32 workspaceId;
        bytes32 merkleRoot;
        uint32 leafCount;
        bytes32 manifestHash;
        uint64 anchoredAt;
        address anchoredBy;
    }

    event ReceiptAnchored(bytes32 indexed paymentId, bytes32 receiptHash, address anchoredBy);
    event ReceiptBatchAnchored(
        bytes32 indexed batchId,
        bytes32 indexed workspaceId,
        bytes32 merkleRoot,
        uint32 leafCount,
        bytes32 manifestHash,
        address anchoredBy
    );

    mapping(bytes32 paymentId => Receipt) private _receipts;
    mapping(bytes32 receiptHash => bool) private _usedReceiptHashes;
    mapping(bytes32 batchId => ReceiptBatch) private _batches;

    constructor(address admin) {
        if (admin == address(0)) revert ZeroAddress();
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
    }

    /// @notice Emergency stop. PAUSER_ROLE only.
    function pause() external onlyRole(PAUSER_ROLE) {
        _pause();
    }

    /// @notice Lifts the emergency stop. PAUSER_ROLE only.
    function unpause() external onlyRole(PAUSER_ROLE) {
        _unpause();
    }

    /// @notice Records one payment's receipt hash, once. EVIDENCE_ANCHOR_ROLE only.
    /// @dev Only the hash goes on chain. Anyone holding the receipt can recompute it and compare.
    function anchorReceipt(bytes32 paymentId, bytes32 receiptHash)
        external
        onlyRole(EVIDENCE_ANCHOR_ROLE)
        whenNotPaused
    {
        if (paymentId == bytes32(0)) revert ZeroId();
        if (receiptHash == bytes32(0)) revert ZeroHash();
        if (_receipts[paymentId].anchoredAt != 0) revert ReceiptAlreadyAnchored(paymentId);
        if (_usedReceiptHashes[receiptHash]) revert ReceiptHashAlreadyUsed(receiptHash);
        _usedReceiptHashes[receiptHash] = true;
        _receipts[paymentId] =
            Receipt({receiptHash: receiptHash, anchoredAt: uint64(block.timestamp), anchoredBy: msg.sender});
        emit ReceiptAnchored(paymentId, receiptHash, msg.sender);
    }

    /// @notice Records many receipts as one Merkle root. EVIDENCE_ANCHOR_ROLE only.
    /// @dev Costs about the same however many receipts the batch holds.
    function anchorReceiptBatch(
        bytes32 batchId,
        bytes32 workspaceId,
        bytes32 merkleRoot,
        uint32 leafCount,
        bytes32 manifestHash
    ) external onlyRole(EVIDENCE_ANCHOR_ROLE) whenNotPaused {
        if (batchId == bytes32(0) || workspaceId == bytes32(0)) revert ZeroId();
        if (merkleRoot == bytes32(0)) revert ZeroHash();
        if (leafCount == 0) revert ZeroLeafCount();
        if (_batches[batchId].anchoredAt != 0) revert BatchAlreadyAnchored(batchId);
        _batches[batchId] = ReceiptBatch({
            workspaceId: workspaceId,
            merkleRoot: merkleRoot,
            leafCount: leafCount,
            manifestHash: manifestHash,
            anchoredAt: uint64(block.timestamp),
            anchoredBy: msg.sender
        });
        emit ReceiptBatchAnchored(batchId, workspaceId, merkleRoot, leafCount, manifestHash, msg.sender);
    }

    /// @dev Double-hash leaf (OpenZeppelin convention) prevents second-preimage attacks on internal nodes.
    function computeReceiptLeaf(bytes32 paymentId, bytes32 receiptHash) public pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(paymentId, receiptHash))));
    }

    /// @notice Returns whether `proof` shows that the double-hashed leaf for (`paymentId`, `receiptHash`) is in the
    ///         anchored Merkle root for `batchId`.
    /// @dev The anchored `leafCount` on the batch is metadata for off-chain manifest reconciliation only; this
    ///      function does not read or compare `leafCount` to the proof. A successful verification binds the leaf to
    ///      `merkleRoot` via `proof`, not to any claimed tree size—callers must not treat a `true` result as proof of
    ///      how many receipts were in the batch.
    function verifyReceiptProof(bytes32 batchId, bytes32 paymentId, bytes32 receiptHash, bytes32[] calldata proof)
        external
        view
        returns (bool)
    {
        ReceiptBatch storage b = _batches[batchId];
        if (b.anchoredAt == 0) return false;
        return MerkleProof.verifyCalldata(proof, b.merkleRoot, computeReceiptLeaf(paymentId, receiptHash));
    }

    /// @notice The anchored receipt for a payment, with when and who anchored it.
    function getReceipt(bytes32 paymentId) external view returns (Receipt memory) {
        return _receipts[paymentId];
    }

    /// @notice The anchored batch record.
    function getBatch(bytes32 batchId) external view returns (ReceiptBatch memory) {
        return _batches[batchId];
    }
}
