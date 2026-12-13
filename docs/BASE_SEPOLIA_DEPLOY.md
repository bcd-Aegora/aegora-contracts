# Base Sepolia deployment runbook (Protocol V2, human-gated)

This document is for a **human operator** only. It describes how to deploy Aegora Protocol V2 to Base Sepolia (`chainId` **84532**) using `script/DeployProtocolV2.s.sol` and validate the result with `script/VerifyDeployment.s.sol`. No step here should be executed by an unattended agent without explicit human approval.

**Network:** Base Sepolia testnet — not production. Testnet deployment does **not** substitute for an external security audit or mainnet readiness.

---

## Go or no-go gate

**Stop here** unless every item below is satisfied. Record evidence (links, signatures, dates) before proceeding.

| # | Gate | Status / action |
| --- | --- | --- |
| G1 | **ADR-0014** (`aegora-docs/adr/0014-onchain-protocol-v2.md`) status line is **Accepted** | As of this writing: **Proposed** (becomes Accepted when `feat/protocol-v2` is merged). **Do not broadcast to Base Sepolia until Accepted.** |
| G2 | **CI green** on `main` / approved merge target (`forge fmt --check`, `FOUNDRY_PROFILE=ci forge test`, Slither, ABI export, snapshot) | Operator confirms: ☐ |
| G3 | **External security audit** | **Not performed** as of this writing. A testnet deploy does **not** imply audit clearance or production readiness. |
| G4 | **Open item A** — no cumulative native-value cap across session-key calls ([ADR-0014](https://github.com/bcd-Aegora/aegora-docs/blob/main/adr/0014-onchain-protocol-v2.md)) | ☑ Resolved in code (`6f48ced`). Code gate passes; human still confirms ADR-0014 **Accepted** on merge, external audit status (G3), and decision record below. |
| G5 | **Open item B** — de-listed hooks cannot `refundFromHook` for open escrows | ☑ Resolved in code (`cf84e84`). Code gate passes; human still confirms ADR-0014 **Accepted** on merge, external audit status (G3), and decision record below (including residual trade-off for de-listed hooks). |
| G6 | Human **protocol owner** has approved this broadcast in writing | ☐ |

### Open-items decision record (A / B)

**A**, **B**, **C**, **E**, **G**, and **H** are resolved in code on `feat/protocol-v2` (`6f48ced`, `cf84e84`, `16263cb`, `b060a6a`, `8875da3`, `ae9303f`); document the owner decision in ADR-0014 Post-review decisions. Before broadcast, a named human still attests awareness of **B**’s residual trade-off (de-listed hooks may still refund) and that **C**'s residual trade-off (account-owner uninstall and reinstall resets its own daily window) is acknowledged, and that **G1**, **G3**, and **G6** are satisfied.

| Item | Decision (`Resolved` / `Accepted risk for testnet`) | Named approver | Date | Notes / link |
| --- | --- | --- | --- | --- |
| A | Resolved in code | | | `6f48ced` |
| B | Resolved in code | | | `cf84e84`; see ADR-0014 residual trade-off |
| C | Resolved in code | | | `16263cb`; residual: account-owner reinstall resets its own daily window (ADR-0014) |
| E | Resolved in code | | | `b060a6a`; deposit success still about 48% under fuzzing |
| G | Resolved in code | | | `8875da3` (`.gitattributes` LF policy) |
| H | Resolved in code | | | `ae9303f` (`MockERC20` moved to `script/mocks/`) |

---

## Replacing only `Aegora7702Executor`

Do not rerun `DeployProtocolV2` to replace one contract: its salted deployments revert where a contract already exists. The executor has no constructor arguments and no roles, so any funded testnet wallet can deploy it:

```powershell
forge create src/accounts/Aegora7702Executor.sol:Aegora7702Executor `
  --rpc-url base_sepolia --interactive --broadcast --verify
```

Enter the key at the prompt, not on the command line. Then:

1. Put the new address in `deployments/baseSepolia-84532.json` and add a row to the replacements table in [`deployments/README.md`](../deployments/README.md).
2. Run `VerifyDeployment` against that manifest.
3. Each account delegated to the old executor delegates to the new one, then calls `incrementSessionEpoch()`. Session key storage carries over between the two.

---

## Preconditions

1. Repository: `aegora-contracts` on the approved branch (typically `main` after merge of `feat/protocol-v2`).
2. Tooling: Foundry (`forge`) matching project CI (see ADR-0014 verification block).
3. Base Sepolia ETH on the **deployer** account for gas (fresh key; see Keys).
4. Role addresses prepared **before** simulation (distinct keys/wallets per spec §3).

---

## Keys and role separation

Per spec §3, each operational role uses a **distinct address**. The **deployer** is a **fresh** key used only for this broadcast; do **not** reuse Anvil default keys or keys from local dev logs.

| Role | Environment variable | Intended holder |
| --- | --- | --- |
| Deployer (broadcast only) | Shell: `DEPLOYER_PRIVATE_KEY` (see below) | Fresh EOA; holds no admin role after the deploy hands `DEFAULT_ADMIN_ROLE` to the timelock |
| `DEFAULT_ADMIN_ROLE` | `TimelockController` deployed by the script (not `ADMIN_ADDRESS`) | Timelock; `ADMIN_ADDRESS` is its proposer and executor; `minDelay` is 2 days on Base Sepolia |
| `REGISTRAR_ROLE` | `REGISTRAR_ADDRESS` | Chain-sync worker |
| `AUTHORIZER_ROLE` | `AUTHORIZER_ADDRESS` | Payment authorizer |
| `EXECUTOR_ROLE` | `EXECUTOR_ROLE` on vault | `EXECUTOR_ADDRESS` — settlement signer |
| `FUND_MANAGER_ROLE` | `FUND_MANAGER_ADDRESS` | Workspace treasury (non-custodial) |
| `PAUSER_ROLE` | `PAUSER_ADDRESS` | Emergency responder |
| `EVIDENCE_ANCHOR_ROLE` | `EVIDENCE_ANCHOR_ADDRESS` | Evidence / Merkle batcher |
| `DISPUTE_RESOLVER_ROLE` | `DISPUTE_RESOLVER_ADDRESS` | Escrow dispute resolver |

**Prohibitions:**

- Operational private keys **never** go into `.env`, backend config, git, or this document.
- `DeployProtocolV2` reverts with `RoleCollision()` if any **two** of the six operational env addresses overlap: `REGISTRAR`, `AUTHORIZER`, `EXECUTOR`, `FUND_MANAGER`, `PAUSER`, `EVIDENCE_ANCHOR` (pairwise check in `_assertSeparation`). `DISPUTE_RESOLVER` is separate but must still be a dedicated address in operations practice.

### Deployer key in PowerShell (session only)

Set only for the current session; use a placeholder value locally — never commit a real key.

```powershell
$env:DEPLOYER_PRIVATE_KEY = '0xYOUR_DEPLOYER_KEY_HEX'
```

Clear when finished (success or abort):

```powershell
Remove-Item Env:DEPLOYER_PRIVATE_KEY -ErrorAction SilentlyContinue
```

Prefer a hardware wallet or `cast wallet` with an encrypted keystore where your process allows; the script still expects `DEPLOYER_PRIVATE_KEY` for `forge script --broadcast`.

---

## Environment variables

Confirm names against `script/DeployProtocolV2.s.sol` (`_readRoles` and `vm.envUint("DEPLOYER_PRIVATE_KEY")`).

| Variable | Required for | Notes |
| --- | --- | --- |
| `ADMIN_ADDRESS` | Deploy | Timelock proposer and executor; the timelock, not this address, holds `DEFAULT_ADMIN_ROLE` |
| `REGISTRAR_ADDRESS` | Deploy | |
| `AUTHORIZER_ADDRESS` | Deploy | |
| `EXECUTOR_ADDRESS` | Deploy | |
| `FUND_MANAGER_ADDRESS` | Deploy | |
| `PAUSER_ADDRESS` | Deploy | |
| `EVIDENCE_ANCHOR_ADDRESS` | Deploy | |
| `DISPUTE_RESOLVER_ADDRESS` | Deploy | |
| `BASE_SEPOLIA_RPC_URL` | `forge script --rpc-url base_sepolia` | Resolved via `foundry.toml` `[rpc_endpoints]` — use a placeholder URL with your provider token in the shell only |
| `BASESCAN_API_KEY` | `--verify` | `foundry.toml` `[etherscan]` for `base_sepolia` |

Example (PowerShell, placeholders only):

```powershell
$env:ADMIN_ADDRESS            = '0xYourAdminMultisig'
$env:REGISTRAR_ADDRESS        = '0xYourRegistrar'
$env:AUTHORIZER_ADDRESS       = '0xYourAuthorizer'
$env:EXECUTOR_ADDRESS         = '0xYourExecutor'
$env:FUND_MANAGER_ADDRESS     = '0xYourFundManager'
$env:PAUSER_ADDRESS           = '0xYourPauser'
$env:EVIDENCE_ANCHOR_ADDRESS  = '0xYourEvidenceAnchor'
$env:DISPUTE_RESOLVER_ADDRESS = '0xYourDisputeResolver'
$env:BASE_SEPOLIA_RPC_URL     = 'https://sepolia.base.org'
$env:BASESCAN_API_KEY         = 'YOUR_BASESCAN_API_KEY'
```

Do **not** persist these in the repo.

---

## Step 1 — Simulation (no broadcast)

Human runs from repo root (`aegora-contracts`):

```powershell
forge script script\DeployProtocolV2.s.sol --rpc-url base_sepolia
```

**Do not** pass `--broadcast`.

**Expected:**

- Script completes without `RoleCollision()` or `UnsupportedChain`.
- Console / trace shows planned CREATE2 deployments and role grants.
- On chain **84532**, the script allowlists **Base Sepolia Circle testnet USDC** only: `0x036CbD53842c5426634e7929541eC2318f3dCF7e` (see `BASE_SEPOLIA_USDC` in the deploy script).
- On Anvil (**31337**) only, the script also deploys local mocks `mUSDC` / `mEURC` via `MockERC20`.

**Resolved (open item H, `ae9303f`):** `DeployProtocolV2.s.sol` imports `MockERC20` from `script/mocks/`; no import from `test/` remains. Local mocks are deployed only on Anvil.

Record simulation output (planned addresses, gas estimates) for operator review.

---

## Step 2 — Broadcast (human-approved)

Proceed only after **go/no-go gate** pass and explicit approval.

```powershell
forge script script\DeployProtocolV2.s.sol --rpc-url base_sepolia --broadcast --verify
```

- `--verify` requires `BASESCAN_API_KEY` in the environment.
- On success, Foundry writes `deployments\baseSepolia-84532.json` and broadcast logs under `broadcast\`.

If broadcast fails partway through, **do not** hand-edit the manifest. See Rollback stance.

---

## Step 3 — Verify on chain

```powershell
$env:MANIFEST_PATH = 'deployments/baseSepolia-84532.json'
forge script script\VerifyDeployment.s.sol --rpc-url base_sepolia
```

**Expected:** exit code **0**, `Script ran successfully.`, and **no** failure lines from `console2.log` (any failure makes `VerifyDeployment` revert with `VerifyDeployment: failures found`).

Checks include: bytecode present, wiring (`PaymentManager.registry`, `SpendVault` ↔ `PaymentManager`, `EscrowHook.vault`), role separation (including pairwise-distinct operational holders), deployer hand-off, and `EscrowHook` allowlisted.

**If any failure appears:**

1. **Stop** — do not re-run broadcast.
2. **Do not** edit `deployments\baseSepolia-84532.json` to “fix” verifier results.
3. Escalate to the **protocol owner** with verifier output and `broadcast\` logs.

---

## Step 4 — Commit the manifest

Only after Step 3 passes with exit code 0:

```powershell
git add deployments\baseSepolia-84532.json
git commit -m "deploy: Base Sepolia protocol v2 manifest (chain 84532)"
```

Stage **only** that manifest file (not `broadcast/`, not `.env`, not keys).

---

## Rollback stance

- Contracts are **non-upgradeable**. There is no on-chain upgrade path.
- A failed or incorrect deploy is addressed by a **new** deploy. If initialization bytecode or constructor wiring changes, update CREATE2 **salts** in the deploy script (never reuse a salt for changed init code) so addresses do not collide with a broken deployment.
- **Emergency response (operational):**
  - **Pause** `AegoraRegistry`, `AegoraSpendVault`, `AegoraPaymentManager`, and `AegoraEscrowHook` using `PAUSER_ROLE` (`pause()` on each contract).
  - **Revoke agents** via registry / vault paths (e.g. `Registry.setAgentStatus(..., Revoked)`, `SpendVault.revokeAgent`) and payment `revoke` as appropriate.
- **Why `withdraw` and escrow refunds still work while paused (gap 8):** Revocation and pause are designed so the kill switch blocks *new* risky writes (`authorize`, `settle`, registrar mutations, etc.) but **does not** trap custodied funds. `FUND_MANAGER_ROLE` `withdraw` on the vault and escrow refund paths (`refundFromHook` / `refundExpired` / dispute resolution flows that release funds) remain available so operators can return funds and unwind escrows during an incident. `refundFromHook` accepts **allowlisted hooks or hooks that previously settled through the vault** (not only currently allowlisted hooks). Pausing is not a substitute for revoking compromised agents; pausing does **not** block refunds.

---

## Post-deploy checklist

Record in your ops tracker (not in git secrets):

| Contract | Address | Basescan link |
| --- | --- | --- |
| `AegoraRegistry` | | `https://sepolia.basescan.org/address/0x…` |
| `AegoraEvidenceRegistry` | | |
| `AegoraPaymentManager` | | |
| `AegoraSpendVault` | | |
| `AegoraEscrowHook` | | |
| `Aegora7702Executor` | | |
| `AegoraPolicyModule` | | |

- [ ] Manifest committed: `deployments/baseSepolia-84532.json`
- [ ] Verifier exit 0 archived
- [ ] Role holders match intended matrix (spec §3)
- [ ] Base Sepolia USDC allowlisted on `AegoraRegistry`
- [ ] Backend / indexer teams pointed at **`artifacts-export/v2/`** for ABIs (`npm run export:abis` on the deployed commit)
- [ ] Deployer key cleared from shell (`Remove-Item Env:DEPLOYER_PRIVATE_KEY`)
- [ ] No private keys or RPC URLs with tokens committed

---

## Reference

| Artifact | Path |
| --- | --- |
| Deploy script | `script/DeployProtocolV2.s.sol` |
| Verify script | `script/VerifyDeployment.s.sol` |
| RPC alias | `base_sepolia` → `${BASE_SEPOLIA_RPC_URL}` in `foundry.toml` |
| Etherscan verify | `[etherscan.base_sepolia]` in `foundry.toml` |
| Manifest schema | `deployments/README.md` |
| ADR | `aegora-docs/adr/0014-onchain-protocol-v2.md` |

**Agent policy:** Automated coding agents must **not** run Base Sepolia `--broadcast`, set deployer keys, or commit manifests unless a human completes this runbook.