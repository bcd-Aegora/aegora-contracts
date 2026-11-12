# Deployments

Manifests record `chainId` + contract addresses after deploy.

Example (produced by `npx hardhat run scripts/deploy-local.mjs`):

```json
{
  "chainId": 31337,
  "deployer": "0x…",
  "contracts": {
    "AegoraRegistry": "0x…",
    "AegoraPaymentManager": "0x…"
  }
}
```

Do not commit private keys. Backend env vars: `AEGORA_REGISTRY_ADDRESS`, `AEGORA_PAYMENT_MANAGER_ADDRESS`.
