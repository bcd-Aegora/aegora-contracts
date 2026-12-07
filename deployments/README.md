# Deployments

Manifests record `chainId` + contract addresses after deploy.

Example (produced by `npx hardhat run scripts/deploy-local.mjs`):

```json
{
  "chainId": 31337,
  "deployer": "0x…",
  "contracts": {
    "AegoraRegistry": "0x…",
    "AegoraPaymentManager": "0x…",
    "AegoraSpendVault": "0x…",
    "MockERC20": "0x…"
  }
}
```

Do not commit private keys. Backend env vars: `AEGORA_REGISTRY_ADDRESS`, `AEGORA_PAYMENT_MANAGER_ADDRESS`, `AEGORA_SPEND_VAULT_ADDRESS`.

The local manifest is deployment metadata, not an ABI. ABI files live in `artifacts-export/`; ABI-only files are named `*.abi.json`, while full export files remain `*.json`.
