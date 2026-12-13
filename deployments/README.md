# Deployment manifests (schema v2)

Manifests record deterministic contract addresses, role grants, and allowlists after a deploy. They are consumed by `script/VerifyDeployment.s.sol` and by off-chain integrators.

## Files

| File | Origin |
| --- | --- |
| `anvil-31337.json` | Local Anvil (`chainId` 31337): `forge script script/DeployProtocolV2.s.sol --rpc-url local --broadcast`, or integration tests. **Generated** — do not commit unless explicitly approved. |
| [`baseSepolia-84532.json`](baseSepolia-84532.json) | Committed Protocol V2 deployment on Base Sepolia testnet (chain ID 84532). See the [deployment runbook](../docs/BASE_SEPOLIA_DEPLOY.md). |

Transaction hashes are **not** stored in the manifest; they live under Foundry’s `broadcast/` logs for that run (plan gap 9).

### Base Sepolia replacements

A contract replaced on its own with `forge create` leaves no `broadcast/` log and does not change the manifest's `deployedAt`, so record it here.

| Date | Contract | Address | Transaction | Commit |
| --- | --- | --- | --- | --- |
| 2026-12-13 | `Aegora7702Executor` | `0xe6231C756a0E613A4aD3822B0392986d1f7ab1F5` | `0xab4966cda73b3512b336cf33b20ff9c5ae4c3159ba88fd21804f14d1ad1bbfd8` | `49c1436` |

The previous executor (`0x2CBA4CCE8501300F58275E1F8f0aD5f82230a068`, commit `3b387e3`) accepts session key selectors that the current code rejects. Do not delegate to it.

The legacy `hardhat-31337.json` manifest belongs to Protocol V1.

## Schema v2 fields

| Field | Type | Description |
| --- | --- | --- |
| `schemaVersion` | `uint` | Always `2` for Protocol V2. |
| `chainId` | `uint` | `31337` (Anvil) or `84532` (Base Sepolia). |
| `networkName` | `string` | `anvil` or `baseSepolia`. |
| `deployer` | `address` | Broadcast sender at deploy time. |
| `deployedAt` | `uint` | `block.timestamp` when the manifest was written. |
| `settlementAsset` | `address` | Primary allowlisted settlement asset; local deployments use mUSDC and Base Sepolia uses USDC. |
| `contracts` | `object` | Addresses: `AegoraRegistry`, `AegoraEvidenceRegistry`, `AegoraPaymentManager`, `AegoraSpendVault`, `AegoraEscrowHook`, `Aegora7702Executor`, `AegoraPolicyModule`, `TimelockController` (holds `DEFAULT_ADMIN_ROLE`). |
| `roles` | `object` | Per-contract role holders (e.g. `AegoraPaymentManager.SETTLER_ROLE` must equal `AegoraSpendVault`). |

Example shape (addresses illustrative):

```json
{
  "schemaVersion": 2,
  "chainId": 31337,
  "networkName": "anvil",
  "deployer": "0x…",
  "deployedAt": 1,
  "settlementAsset": "0x…",
  "contracts": {
    "AegoraRegistry": "0x…",
    "AegoraEvidenceRegistry": "0x…",
    "AegoraPaymentManager": "0x…",
    "AegoraSpendVault": "0x…",
    "AegoraEscrowHook": "0x…",
    "Aegora7702Executor": "0x…",
    "AegoraPolicyModule": "0x…",
    "TimelockController": "0x…"
  },
  "roles": {
    "AegoraRegistry": {
      "DEFAULT_ADMIN_ROLE": "0x…",
      "REGISTRAR_ROLE": "0x…",
      "PAUSER_ROLE": "0x…"
    }
  }
}
```

Local mocks (`MockERC20` mUSDC / mEURC) are deployed on Anvil by the script; `settlementAsset` identifies mUSDC for Backend adapters. Asset allowlisting is set on `AegoraRegistry` during deploy.

## Verify

```powershell
$env:MANIFEST_PATH = 'deployments/anvil-31337.json'
forge script script/VerifyDeployment.s.sol --rpc-url local
```

Exit code `0` means no verifier failures were reported.

## Secrets

Do not commit private keys, `.env`, or RPC URLs. Role addresses may appear in manifests; operational keys stay in the shell or HSM only.

ABI files for integrators: `artifacts-export/v2/` (`npm run export:abis`).