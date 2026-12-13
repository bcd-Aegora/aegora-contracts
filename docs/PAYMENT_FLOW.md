# Payment flow: from request to settlement

This describes the on-chain mode (`PAYMENT_MANAGER_MODE=rpc-v2`). In the backend's default `inprocess` mode nothing is sent to a chain.

## Why a blockchain

An agent spends money on its own. A rule kept only in our database can be changed or skipped by whoever runs the server. Putting custody and the final checks in contracts means:

- funds move only for a payment that matches its authorization exactly (agent, recipient, asset, amount);
- a payment above the agent's autonomous limit also needs a signature from an approver wallet, which the backend does not hold;
- daily limits and the kill switch are enforced by the vault;
- the authorization and settlement history can be checked by anyone.

## Sequence

```mermaid
sequenceDiagram
    actor Agent
    participant API as Backend
    actor Approver
    participant Reg as AegoraRegistry
    participant PM as PaymentManager
    participant Vault as SpendVault
    participant Payee as Provider
    participant Ev as EvidenceRegistry

    Note over API,Reg: Earlier: agents, providers, policy hash and limits are synced to Reg
    Agent->>API: preflight (provider, amount, asset, network)
    API->>API: check policy and risk
    alt BLOCK
        API-->>Agent: refused with reason codes (nothing on chain)
    else REVIEW
        API->>Approver: typed data to sign (EIP-712)
        Approver-->>API: signature
    end
    API->>PM: authorize(terms, signatures)
    PM->>Reg: agent, provider, policy and limits still valid?
    API->>Vault: executePayment(paymentId, ...)
    Vault->>Vault: balance and daily limit
    Vault->>PM: consume(paymentId)
    PM->>Reg: check again
    Vault->>Payee: transfer USDC
    API->>Ev: anchorReceipt(paymentId, receiptHash)
```

`anchorReceipt` happens only when `EVIDENCE_ANCHOR_MODE=rpc-v2`. With `rpc-v2-batch`, receipts wait until `POST /v1/receipts/anchor-batch` anchors them together under one Merkle root (`anchorReceiptBatch`), and `GET /v1/receipts/{id}/proof` returns the proof for one receipt. Batching has not been run on Base Sepolia.

## What runs where

| Off chain (backend) | On chain (contracts) |
| --- | --- |
| Full policy: categories, verified providers, rate limits, risk | Hard limit and autonomous limit per agent and asset |
| ALLOW / REVIEW / BLOCK decision and reason codes | Approver signature check, single use, expiry |
| Policy text | Policy hash, version and expiry |
| Receipt contents | Receipt hash |
| Preparing and tracking transactions | Custody, daily limit, transfer, kill switch |

## Trust assumptions

State these plainly if asked.

- The **registrar key** (held by the backend) sets agents, limits and the approver list. Someone who stole it could add their own approver.
- Below the autonomous limit, the **authorizer and executor keys** are enough; no human signs.
- The app sets the approval threshold to **1**. The contract supports m-of-n.
- Policy rules such as categories and rate limits are enforced **only by the backend**.
- The contracts have **no external audit** and are for testnet use.

## Built in the contracts, not used by the app yet

| Feature | State |
| --- | --- |
| Escrow (`AegoraEscrowHook`) | Tested; the app never sets a hook |
| EIP-7702 session keys (`Aegora7702Executor`) | Tested; not called by the app |
| ERC-7579 module (`AegoraPolicyModule`) | Tested; not called by the app |

## Demo on Base Sepolia

A person runs this; it sends real testnet transactions and needs the role keys.

### 1. One approved payment

`aegora-backend` has a script that does the whole flow with a fresh test agent and prints BaseScan links:

```bash
npm run build
npm run chain:v2-proof
```

Set these in the shell for that run only (the script does not read `.env`, and keys must never be committed):

| Variable | Value |
| --- | --- |
| `BLOCKCHAIN_RPC_URL` | A Base Sepolia RPC URL |
| `CHAIN_ID` | `84532` |
| `AEGORA_DEPLOYMENT_MANIFEST_PATH` | Path to `deployments/baseSepolia-84532.json` |
| `PAYMENT_AUTHORIZER_PRIVATE_KEY` | Holder of `AUTHORIZER_ROLE` |
| `SETTLEMENT_SIGNER_PRIVATE_KEY` | Holder of `EXECUTOR_ROLE` |
| `V2_PROOF_REGISTRAR_PRIVATE_KEY` | Holder of `REGISTRAR_ROLE` |
| `V2_PROOF_FUND_MANAGER_PRIVATE_KEY` | Holder of `FUND_MANAGER_ROLE`; this wallet holds the USDC |
| `V2_PROOF_APPROVER_PRIVATE_KEY` | Any other wallet; it only signs |

The default amount is 0.10 USDC and it is paid back to the fund manager, so free faucet USDC lasts. The sending wallets need Base Sepolia ETH for gas.

### 2. One blocked payment

- **In the app:** send a preflight above the policy's limit. The answer is `BLOCK` with a reason code, and no transaction is created.
- **In the contracts:** show that the chain refuses it too, even if the backend did not:

```bash
forge test --match-test "test_authorize_rejectsAboveHardLimit|test_authorize_aboveAutonomousWithoutApprovalsReverts" -vv
```

## Note on BaseScan verification

The deployed contracts were built from the source as it was at deployment. Comments added later do not change the compiled instructions, but they do change the metadata hash at the end of the bytecode. For an exact source match, verify from the commit that was deployed.
