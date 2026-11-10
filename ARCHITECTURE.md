# Smart Contract Architecture

## V1

Aligned with `aegora-docs` ADR-0010 and `architecture/NAMING.md`.

### AegoraRegistry
Anchors agent/provider/policy references, active status, and hard-limit commitments. Compact receipt/evidence hashes may also be recorded here or via PaymentManager events.

### AegoraPaymentManager
Records bound payment authorizations and prevents replay. Settlement is performed only through a controlled signer after authorization matches amount, recipient, asset, network, policy/approval references, and expiry.

A policy hash alone does not enforce spending. See ADR-0010.

Blockchain is used where tamper resistance/shared verification adds value. PostgreSQL remains the operational store.
