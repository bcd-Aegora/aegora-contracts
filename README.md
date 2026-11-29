# Aegora Contracts

Solidity contracts, Hardhat tests, deployment scripts, ABI exports and deployment manifests.

**System PRD/ADRs:** https://github.com/bcd-Aegora/aegora-docs  
**Naming:** https://github.com/bcd-Aegora/aegora-docs/blob/main/architecture/NAMING.md  
**Enforcement model:** ADR-0010 (controlled signer gated by `AegoraPaymentManager`)

## V1 surface

| Contract | Role |
|---|---|
| `AegoraRegistry` | Agent/provider/policy anchors, status, hard limits, evidence hashes |
| `AegoraPaymentManager` | Bound payment authorizations, exact-field `consume`, replay lock |
| `MockERC20` | Local/test asset only |

A policy hash alone does **not** enforce spending. The controlled signer must call `consume` only after `isReadyForSettlement` matches amount, `payTo`, asset, and agent.

## Setup

Requires Node.js **20.x or 22.x** (Hardhat 2 does not officially support Node 25+).

```bash
npm ci
npm run compile
npm test
npm run export:abis
```

Ephemeral in-process deploy (writes `deployments/hardhat-<chainId>.json`, chain exits with the process):

```bash
npm run deploy:local
```

Persistent local chain (for backend `EVIDENCE_ANCHOR_MODE=rpc`):

```bash
npm run node                 # terminal A — leave running on :8545
npm run deploy:localhost     # terminal B — redeploy after every node restart
```

Then in `aegora-backend`: `npm run demo:env:hardhat` and `npm run demo:smoke:chain` (see backend `docs/HARDHAT_EVIDENCE.md`).

Exported ABIs live in `artifacts-export/` for backend/frontend integration (`AEGORA_REGISTRY_ADDRESS`, `AEGORA_PAYMENT_MANAGER_ADDRESS`).

## Layout

```text
aegora-contracts/
├── contracts/
│   ├── AegoraRegistry.sol
│   ├── AegoraPaymentManager.sol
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
