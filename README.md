# Aegora Contracts

Solidity contracts, Hardhat tests, deployment scripts, ABI exports and deployment manifests.

**System PRD/ADRs:** https://github.com/bcd-Aegora/aegora-docs  
**Naming:** https://github.com/bcd-Aegora/aegora-docs/blob/main/architecture/NAMING.md  
**Enforcement model:** ADR-0010 (controlled signer gated by `AegoraPaymentManager`)

## Layout

```text
aegora-contracts/                 ← this repository root
├── contracts/                    ← Solidity sources (*.sol)
│   ├── AegoraRegistry.sol
│   ├── AegoraPaymentManager.sol
│   └── test/MockERC20.sol        ← local/testnet payment asset (when added)
├── test/                         ← Hardhat tests
├── scripts/                      ← deploy / export scripts
├── deployments/                  ← chain ID + address manifests
├── artifacts-export/             ← versioned ABIs for backend/frontend
├── templates/                    ← CI example (not live — enable after Hardhat)
├── .github/                      ← CODEOWNERS (no active workflow yet)
├── ARCHITECTURE.md
├── SECURITY.md
├── AGENTS.md
└── README.md
```

Folders such as `contracts/` may currently only contain a `.gitkeep` so Git keeps an empty directory until the first real file is added.

**CI:** GitHub Actions is **disabled for now** (no `package.json` / lockfile yet). When Hardhat is set up, copy `templates/ci.example.yml` → `.github/workflows/ci.yml` and commit `package-lock.json`.

## Engineering conventions

- Assignment baseline: deploy and demonstrate Solidity on a **local Hardhat node**, with frontend/backend integration.
- Optional public demo: testnet; never substitute the testnet for assessed local-node requirements.
- V1 public surface is **`AegoraRegistry` + `AegoraPaymentManager`**. Do not introduce `PolicyRegistry` / `ProviderRegistry` / `ReceiptRegistry` as separate top-level contracts.
- Solidity value/authorization changes require negative tests, access control tests and explicit trust-boundary review.
- On-chain policy hashes are not sufficient to enforce spending; settlement must pass `AegoraPaymentManager` authorization (ADR-0010).
- Export versioned ABIs and deployment manifests with chain ID/address. Avoid copy-pasting ABI JSON into frontend/backend manually.
- Keep sensitive payloads, PII, and raw prompts off-chain.
