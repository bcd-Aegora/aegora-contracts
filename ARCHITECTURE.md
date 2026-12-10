# Smart Contract Architecture — Protocol V2

Authoritative product spec: [`../aegora-docs/specs/2026-12-09-onchain-protocol-v2-design.md`](../aegora-docs/specs/2026-12-09-onchain-protocol-v2-design.md) (§3 topology and role matrix).  
Decision record: [`../aegora-docs/adr/0014-onchain-protocol-v2.md`](../aegora-docs/adr/0014-onchain-protocol-v2.md).  
Implementation plan (resolved gaps): [`../aegora-docs/plans/2026-12-09-onchain-protocol-v2.md`](../aegora-docs/plans/2026-12-09-onchain-protocol-v2.md).

Seven non-upgradeable runtime contracts (plus an OpenZeppelin `TimelockController` that holds `DEFAULT_ADMIN_ROLE`) deploy with deterministic CREATE2 salts (`keccak256("aegora.v2.<Name>")`) through the canonical deployer. No circular dependencies: governance contracts hold state only; `AegoraSpendVault` is the sole `SETTLER_ROLE` holder and the only contract that consumes `PaymentManager` authorizations during settlement.

## Dependency graph (spec §3)

```text
             ┌───────────────────────┐      ┌──────────────────────────┐
             │    AegoraRegistry     │      │  AegoraEvidenceRegistry  │
             │ (workspaces, agents,  │      │ (single receipts +       │
             │  providers, policies, │      │  Merkle batch roots)     │
             │  approvers, assets,   │      └──────────────────────────┘
             │  hooks)               │
             └───────────▲───────────┘
                         │ reads (view)
         ┌───────────────┼───────────────┬────────────────────┐
         │               │               │                    │
┌────────┴────────┐ ┌────┴────────────┐ ┌┴──────────────────┐ ┌┴──────────────────┐
│ AegoraPayment   │ │ AegoraSpendVault│ │ Aegora7702Executor│ │ AegoraPolicyModule│
│ Manager (EIP712)│◄┤ (multi-asset)   │ │ (EIP-7702 EOA     │ │ (ERC-7579 smart   │
└─────────────────┘ └────────┬────────┘ │  session keys)    │ │  account hook)    │
                             │ optional └───────────────────┘ └───────────────────┘
                    ┌────────▼────────┐
                    │ AegoraEscrowHook│ (IAegoraSettlementHook)
                    └─────────────────┘
```

- `AegoraRegistry` — pure governance state (no ERC-20 custody).
- `AegoraEvidenceRegistry` — independent of settlement execution.
- `AegoraPaymentManager` — EIP-712 human approval gate; `consume` is `SETTLER_ROLE` only (`SpendVault`).
- `AegoraSpendVault` — custodies balances; `executePayment` calls `paymentManager.consume` then transfers or routes to a hook.
- `AegoraEscrowHook` — optional escrow; only the vault may call `onSettled`.
- `Aegora7702Executor` / `AegoraPolicyModule` — optional enforcement on delegated EOAs and ERC-7579 accounts; both read `AegoraRegistry` for kill-switch and policy checks.

## Role separation (spec §3)

| Role | Owning contract(s) | Intended holder | Explicit prohibition |
| --- | --- | --- | --- |
| `DEFAULT_ADMIN_ROLE` | All RBAC contracts | `TimelockController` deployed by the script; its proposer and executor are `ADMIN_ADDRESS` (governance multisig). The deployer holds no admin role after hand-off. | Never in backend runtime `.env`. |
| `REGISTRAR_ROLE` | `AegoraRegistry` | Chain-sync worker | Must not share an address with `AUTHORIZER_ROLE`, `EXECUTOR_ROLE`, `FUND_MANAGER_ROLE`, or `PAUSER_ROLE`. |
| `AUTHORIZER_ROLE` | `AegoraPaymentManager` | Payment authorizer key | Cannot edit registry limits or reactivate paused agents. |
| `SETTLER_ROLE` | `AegoraPaymentManager` | `AegoraSpendVault` only | Never an EOA or other contract in verified manifests. |
| `EXECUTOR_ROLE` | `AegoraSpendVault` | Controlled settlement signer / 7702 EOA | Cannot authorize payments or change limits. |
| `FUND_MANAGER_ROLE` | `AegoraSpendVault` | Workspace treasury (non-custodial) | Never a backend service key. |
| `PAUSER_ROLE` | Registry, PaymentManager, SpendVault, EscrowHook | Emergency responder | Never backend operator/executor keys. |
| `EVIDENCE_ANCHOR_ROLE` | `AegoraEvidenceRegistry` | Evidence / Merkle batcher | No financial privileges. |
| `DISPUTE_RESOLVER_ROLE` | `AegoraEscrowHook` | Workspace arbitration / finance ops | Cannot pull funds outside a `Disputed` escrow. |

Revocation paths (`revoke`, registry `Revoked`, vault `revokeAgent`, etc.) are **not** pause-gated (plan gap 8) so the kill switch works during a pause.

## Resolved spec gaps (plan + ADR-0014)

Implementations follow the plan’s **Resolved Spec Gaps** items 1–11, including vault funding (`approve(spendVault)` up to hard limit), session-key `execute`-only batching, escrow refund allowances, ERC-7579 `execType == 0x00`, unsigned `approvalRef` / `requiresApproval`, workspace-scoped providers, submitted-escrow grace refunds, non-paused revocation, manifest schema without in-script tx hashes, **`enforceVaultOnly` vault approvals (gap 10)**, and **required Registry on `Aegora7702Executor` (gap 11)**.

**Resolved open items (code on `feat/protocol-v2`):**

- **A (RESOLVED, `6f48ced`)** — Cumulative native-value cap across session-key calls: `maxCumulativeNativeValue` / `cumulativeNativeSpent` on `SessionKeyConfig` / `SessionKey`; checked after `maxNativeValuePerCall` on every session call; `InvalidNativeCap` if cumulative is below per-call max; reset on re-configure or epoch increment; owner self-calls uncapped.
- **B (RESOLVED, `cf84e84`)** — `refundFromHook` accepts allowlisted hooks or hooks that have settled through the vault; refunds do not check asset allowlist. **Residual trade-off:** a de-listed compromised hook can still credit vault balances up to what it transfers in; de-listing no longer blocks refunds—pause the hook and block new `executePayment` instead (gap 8: pause does not block refunds).

- **C (RESOLVED, `16263cb`)** — Install epoch: each `onInstall` bumps `_installEpoch[account]`; daily limit and spend are keyed by epoch, so a reinstall starts at zero. Residual trade-off below.
- **E (RESOLVED, `b060a6a`)** — Invariant handler rotates to a fresh agent after revoke or pause; deterministic test `test_handlerKeepsSettlingAfterRevoke` locks the behavior.
- **G (RESOLVED, `8875da3`)** — `.gitattributes` enforces LF for text files.
- **H (RESOLVED, `ae9303f`)** — `MockERC20` lives in `script/mocks/`; `DeployProtocolV2.s.sol` no longer imports from `test/`.

**Open items (unresolved):** **D**, **F**, **I** per ADR-0014, plus the no-external-audit statement.

**Known limitations:**

- **C (residual)** — Reinstall starts fresh, but the account owner can reset its own daily window by uninstalling and reinstalling the hook. Agents cannot trigger module lifecycle calls.
- **D** — Policy binds only ERC-7579 accounts that install the hook; non-compliant accounts can bypass on-chain guardrails.
- **E (residual)** — Agent rotation keeps settlement fuzzing active, but under fuzzing `deposit` still succeeds on about 48% of attempts.

## Safety posture

- Multi-asset amounts use integer base units end-to-end.
- Human approvals are EIP-712 with ascending signer order and workspace threshold checks.
- Contracts are **unaudited**; Slither and tests are necessary but not sufficient for mainnet use.