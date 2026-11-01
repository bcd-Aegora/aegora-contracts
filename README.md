# Aegora Contracts

Solidity contracts, Hardhat tests, deployment scripts, ABI exports and deployment manifests.

**System PRD/ADRs:** https://github.com/bcd-Aegora/aegora-docs

## Layout

```text
aegora-contracts/                 ← this repository root
├── contracts/                    ← Solidity sources (*.sol)
│   ├── PolicyRegistry.sol
│   ├── ProviderRegistry.sol
│   └── ReceiptRegistry.sol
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
- Keep contracts small and security-reviewable: policy commitment, provider registry, receipt anchors; add a payment guard only where the genuine signer/payment architecture requires enforcement.
- Solidity value/authorization changes require negative tests, access control tests and explicit trust-boundary review.
- On-chain policy hashes are not sufficient to enforce off-chain wallet budgets.
- Export versioned ABIs and deployment manifests with chain ID/address. Avoid copy-pasting ABI JSON into frontend/backend manually.
- Keep contract scope evidence-focused. No sensitive payloads, PII, or raw prompts on-chain.
