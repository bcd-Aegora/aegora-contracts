<p align="center">
  <img src="https://github.com/bcd-Aegora/aegora-frontend/raw/main/public/aeri/aegora-brand-mark.png" alt="Aegora" width="128" />
</p>

# Aegora Contracts

Solidity contracts, Hardhat tests, deployment scripts, ABI exports and deployment manifests.

**System PRD/ADRs:** https://github.com/bcd-Aegora/aegora-docs  
**Naming:** https://github.com/bcd-Aegora/aegora-docs/blob/main/architecture/NAMING.md  
**Enforcement model:** ADR-0010 (controlled signer gated by `AegoraPaymentManager`)

## V1 surface

| Contract               | Role                                                                |
| ---------------------- | ------------------------------------------------------------------- |
| `AegoraRegistry`       | Agent/provider/policy anchors, status, hard limits, evidence hashes |
| `AegoraPaymentManager` | Bound payment authorizations, exact-field `consume`, replay lock    |
| `AegoraSpendVault`     | Per-agent balances, daily limits, pays only after `consume` succeeds |
| `MockERC20`            | Local/test asset only                                               |

A policy hash alone does **not** enforce spending. The controlled signer must call `consume` only after `isReadyForSettlement` matches amount, `payTo`, asset, and agent.

## Setup

Requires Node.js **20.x or 22.x** (Hardhat 2 does not officially support Node 25+).

```bash
npm ci
npm run compile
npm test
npm run export:abis
```

Persistent local chain (for backend `EVIDENCE_ANCHOR_MODE=rpc`):

```bash
npm run node:local           # terminal A — leave running on :8545
npm run deploy:local         # terminal B — redeploy after every node restart
npm run seed:local
npm run verify:local
```

Then in `aegora-backend`: `npm run demo:env:hardhat` and `npm run demo:smoke:chain` (see backend `docs/HARDHAT_EVIDENCE.md`).

Exported ABIs live in `artifacts-export/` for backend/frontend integration (`AEGORA_REGISTRY_ADDRESS`, `AEGORA_PAYMENT_MANAGER_ADDRESS`, `AEGORA_SPEND_VAULT_ADDRESS`).

## Run locally

On a public network, never deploy `MockERC20`; it has unrestricted minting and is test-only.

```bash
npm ci
npm run compile
npm test
npm run node:local
npm run deploy:local
npm run seed:local
npm run verify:local
npm run export:abis
```

| Role                 | Local account                                  | Allowed actions                                      |
| -------------------- | ---------------------------------------------- | ---------------------------------------------------- |
| `DEFAULT_ADMIN_ROLE` | Hardhat signer 0 (deployer)                    | Grant/revoke roles; no operational role after deploy |
| `REGISTRAR_ROLE`     | Hardhat signer 1 / `OPERATOR_ADDRESS`          | Registry registration and policy/evidence anchoring  |
| `AUTHORIZER_ROLE`    | Hardhat signer 1 / `OPERATOR_ADDRESS`          | Create/revoke PaymentManager authorizations          |
| `SETTLER_ROLE`       | AegoraSpendVault only                          | Consume bound PaymentManager authorizations          |
| `EXECUTOR_ROLE`      | Hardhat signer 2 / `SETTLEMENT_SIGNER_ADDRESS` | Execute Vault payments                               |
| `FUND_MANAGER_ROLE`  | Hardhat signer 3 / `FUND_MANAGER_ADDRESS`      | Set daily limits and withdraw vault funds            |
| `PAUSER_ROLE`        | Hardhat signer 4 / `PAUSER_ADDRESS`            | Pause/unpause Registry, PaymentManager and Vault; permanently revoke an agent in the Vault with `revokeAgent` |

## Layout

```text
aegora-contracts/
├── contracts/
│   ├── AegoraRegistry.sol
│   ├── AegoraPaymentManager.sol
│   ├── AegoraSpendVault.sol
│   └── test/MockERC20.sol
├── test/
├── scripts/
├── deployments/
├── artifacts-export/
├── hardhat.config.ts
└── package.json
```

## Engineering conventions

- Prefer OpenZeppelin `AccessControl` + `Pausable`.
- Negative tests for unauthorized calls, mismatches, replay, pause, expiry.
- No upgrade proxies in V1.
- Keep PII / prompts / raw keys off-chain.
- Re-export ABIs after every interface change.
