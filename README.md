<p align="center">
  <img src="https://github.com/bcd-Aegora/aegora-frontend/raw/main/public/aeri/aegora-brand-mark.png" alt="Aegora" width="128" />
</p>

# Aegora Contracts

Solidity Protocol V2: seven non-upgradeable contracts, Foundry tests, Slither gates, ABI exports, and deployment manifests.

[Product docs](https://github.com/bcd-Aegora/aegora-docs) · [Protocol V2 ADR](https://github.com/bcd-Aegora/aegora-docs/blob/main/adr/0014-onchain-protocol-v2.md) · [V2 design](https://github.com/bcd-Aegora/aegora-docs/blob/main/specs/2026-12-09-onchain-protocol-v2-design.md) · [Contract architecture](ARCHITECTURE.md) · [Payment flow](docs/PAYMENT_FLOW.md)

The [Base Sepolia deployment manifest](deployments/baseSepolia-84532.json) records Protocol V2 on testnet (chain ID 84532). It includes contract addresses and role grants for backend integration. The contracts are unaudited and intended for testnet use. See the [deployment runbook](docs/BASE_SEPOLIA_DEPLOY.md) for operator verification.

## V2 runtime contracts

| Contract | Role |
| --- | --- |
| `AegoraRegistry` | Workspace agents, providers, policies, approvers, asset/hook allowlists |
| `AegoraEvidenceRegistry` | Single receipts and Merkle batch roots |
| `AegoraPaymentManager` | Bound authorizations, EIP-712 `m-of-n` approvals, replay locks |
| `AegoraSpendVault` | Multi-asset balances, daily caps, `consume` + settlement (only `SETTLER_ROLE`) |
| `AegoraEscrowHook` | Optional deliverable escrow (`IAegoraSettlementHook`) |
| `Aegora7702Executor` | EIP-7702 session-key enforcement surface |
| `AegoraPolicyModule` | ERC-7579 hook for compliant smart accounts |

A policy hash alone does **not** enforce spending. Settlement requires an authorized `PaymentManager` consumption and role-separated keys (see spec §3).

Integrators use [V2 ABIs](artifacts-export/v2) together with a [schema V2 deployment manifest](deployments/README.md). Legacy V1 ABI exports remain in the parent directory for the backend's V1 adapters.

## Prerequisites

- [Foundry](https://book.getfoundry.sh/) (`forge`, `anvil`, `cast`) — CI pins **forge 1.10.1**
- Node.js **20+** (ABI export only: `npm run export:abis`)
- Python 3.12 + `slither-analyzer==0.11.0` for local Slither (add `forge` to `PATH` so Slither can compile)

```powershell
git submodule update --init --recursive
```

## Command reference

Run from the repo root. On Windows, use the full path to `forge` if it is not on `PATH`.

| Step | Command |
| --- | --- |
| Compile + EIP-170 sizes | `forge build --sizes` |
| Unit / fuzz / invariant tests | `forge test` |
| CI-profile tests (1000 fuzz runs) | `$env:FOUNDRY_PROFILE='ci'; forge test` |
| Format | `forge fmt` |
| Format check (CI) | `forge fmt --check` |
| Gas snapshot | `forge snapshot` |
| Gas snapshot check (CI) | `forge snapshot --check` |
| Static analysis | `slither . --config-file slither.config.json --fail-medium` |
| Export ABIs + manifest | `npm run export:abis` |
| ABI freshness (CI) | `git diff --exit-code artifacts-export/v2` |

## Local deploy and verify (Anvil only)

Use **chain 31337** and **`--rpc-url local`** only. Do not broadcast to Base Sepolia from an agent session.

**Terminal A** — local chain:

```powershell
anvil --port 8545
```

**Terminal B** — set role addresses and `DEPLOYER_PRIVATE_KEY` in the shell only (never commit keys). Use distinct addresses per role; Anvil’s default accounts 0–8 work as **public addresses**. With Foundry 1.10+, use the private keys Anvil prints at startup for the matching indices.

```powershell
$env:DEPLOYER_PRIVATE_KEY = '<shell-only>'
$env:ADMIN_ADDRESS = '<address>'
$env:REGISTRAR_ADDRESS = '<address>'
$env:AUTHORIZER_ADDRESS = '<address>'
$env:EXECUTOR_ADDRESS = '<address>'
$env:FUND_MANAGER_ADDRESS = '<address>'
$env:PAUSER_ADDRESS = '<address>'
$env:EVIDENCE_ANCHOR_ADDRESS = '<address>'
$env:DISPUTE_RESOLVER_ADDRESS = '<address>'

forge script script/DeployProtocolV2.s.sol --rpc-url local --broadcast
```

Verify on-chain state against the written manifest:

```powershell
$env:MANIFEST_PATH = 'deployments/anvil-31337.json'
forge script script/VerifyDeployment.s.sol --rpc-url local
```

Expected: exit code `0` and no failure lines from the verifier. See [deployments/README.md](deployments/README.md) for manifest fields. `deployments/anvil-31337.json`, `broadcast/`, and `out/` are local/generated and must not be committed unless explicitly approved.

## Layout

```text
aegora-contracts/
├── src/                    # V2 contracts
├── test/                   # unit, fuzz, invariant, integration
├── script/                 # DeployProtocolV2.s.sol, VerifyDeployment.s.sol
├── scripts/export-abis.mjs
├── artifacts-export/v2/    # committed V2 ABIs + manifest.json
├── deployments/            # manifest JSON (schema v2); see README there
├── foundry.toml
└── slither.config.json
```

## Engineering conventions

See [AGENTS.md](AGENTS.md): OpenZeppelin `AccessControl` + `Pausable`, custom errors, no upgrade proxies, tests for unauthorized calls and pause/revoke behavior, re-export ABIs after interface changes.