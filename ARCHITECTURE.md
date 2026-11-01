# Smart Contract Architecture

## V1

### PolicyRegistry
Anchors policy hash/version references and revocation/activation evidence.

### ProviderRegistry
Stores compact provider identity/verification references required for verification, not the whole provider profile.

### ReceiptRegistry
Anchors receipt/evidence hashes and settlement references.

Blockchain is used where tamper resistance/shared verification adds value. PostgreSQL remains the operational store.
