# Slither Triage — Protocol V2

Version: 0.11.0  
Command: `slither . --config-file slither.config.json --fail-medium`  
Environment: `PATH` must include Foundry (`forge`) for compilation; Slither invokes `forge build`.

Line references below match the tree at `v2.0.0-rc2` (`7e63ce7`). Re-check them whenever a `src/` file changes. The test-only commit after rc2 (new `authorizeWithApprovers` tests) does not change `src/`, so these references still hold.

## Raw summary (detector results in JSON)

| Run | High | Medium | Low | Informational | Total | `--fail-medium` exit |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Initial (before fixes/triage) | 1 | 4 | 13 | 7 | 25 | non-zero (`1`; PowerShell `LASTEXITCODE=-1`) |
| Final (after fixes/triage) | 0 | 0 | 12 | 6 | 18 | `0` |
| Re-run after Tasks 22–25 (includes the `reentrancy-benign` suppression below) | 0 | 0 | see table | see table | 18 | `0` |
| Re-run at `v2.0.0-rc2` (`7e63ce7`; 51 contracts, 95 detectors). Inline suppressions hide the High and Medium items. | 0 | 0 | 12 (timestamp) | 6 (assembly, cyclomatic-complexity, missing-inheritance) | 18 | `0` |

Full console output (final): `.superpowers/sdd/slither-raw.txt` (gitignored). Initial scan copy: `.superpowers/sdd/slither-raw-clean.txt`. Task 25 re-run: `.superpowers/sdd/slither-task25-suppressed.txt` (gitignored).

## High / Medium / Low findings

| Detector | Location | Severity | Decision | Rationale |
| --- | --- | --- | --- | --- |
| arbitrary-send-eth | `Aegora7702Executor.sol:205` (`_call`) | High | accepted | **Invariant:** session keys cannot reach `_call` without `_validateSessionCall` (fixed target, selector, recipient, value cap, cumulative native cap, registry Active policy); EOA owner self-calls may target arbitrary contracts by design. **Test:** `test_sessionKeyCanCallAllowedTarget`, `test_wrongTargetReverts` in `test/unit/Aegora7702Executor.t.sol`. Disable at line. |
| incorrect-equality | `AegoraSpendVault.sol:173` (`executePayment`) | Medium | accepted | **Invariant:** settlement fails closed if a fee-on-transfer token delivers zero net tokens to the hook; prevents silent under-settlement. **Test:** `test_feeOnTransferHookCountsReceivedAmount` in `test/unit/AegoraSpendVaultExecution.t.sol`. Disable at line. |
| incorrect-equality | `AegoraSpendVault.sol:196` (`refundFromHook`) | Medium | accepted | **Invariant:** refunds credit only the measured inbound balance delta; zero delta indicates FOT or broken transfer and reverts. **Test:** `test_refundFromHookCreditsWithoutResettingSpent` in `test/unit/AegoraSpendVaultExecution.t.sol`. Disable at line. |
| uninitialized-local | `AegoraSpendVault.sol:163` (`hookReceived`) | Medium | fixed | Explicit `uint256 hookReceived = 0`; direct-transfer path intentionally emits `0`. No behavior change. |
| uninitialized-local | `AegoraPaymentManager.sol:104` (`approverCount`) | Medium | fixed | Explicit `uint8 approverCount = 0`; autonomous authorizations record zero approvers. No behavior change. |
| calls-loop | `Aegora7702Executor.sol:205` (`_call` via `executeBatch` at line 159) | Low | accepted | **Invariant:** `executeBatch` is `onlySelf` (owner batch only, gap 2); session keys cannot batch. Each iteration uses the same gated `_call`. **Test:** `test_sessionKeyCannotBatch` in `test/unit/Aegora7702Executor.t.sol`. Suppressed with `_call` disable (same line). |
| reentrancy-benign | `AegoraSpendVault.sol:141` (`executePayment`) | Low | accepted | **Invariant:** `_hookSettled[hook] = true` is written after `paymentManager.consume` and `onSettled`. Safe because `executePayment` is `nonReentrant`, both callees are trusted (PaymentManager, allowlisted hook), and any revert rolls the flag back. Moving the write earlier would not clear the finding (`consume` is also an external call) and would reorder the allowlist check. Suppressed with `slither-disable-next-line` above the function. **Tests:** `test_refundFromDelistedSettledHookSucceeds`, `test_delistedHookStillRefundsOpenEscrow` in `test/unit/AegoraSpendVaultExecution.t.sol` and `test/unit/AegoraEscrowHook.t.sol`. |
| timestamp | `AegoraPaymentManager.sol:142` (`authorize`) | Low | accepted | **Invariant:** authorization expiry uses wall-clock bounds agreed off-chain; ±15s miner skew is immaterial versus hour/day TTLs. **Tests:** PaymentManager unit tests (`test_authorize_*`, consume expiry). |
| timestamp | `AegoraPaymentManager.sol:289` (`consume`) | Low | accepted | Same expiry model as above. **Test:** consume-after-expiry tests in `test/unit/AegoraPaymentManager.t.sol`. |
| timestamp | `AegoraPaymentManager.sol:340` (`isReadyForSettlement`) | Low | accepted | View mirror of consume expiry rules. **Test:** settlement readiness tests in `test/unit/AegoraPaymentManager.t.sol`. |
| timestamp | `AegoraPaymentManager.sol:401` (`_checkLive`) | Low | accepted | Registry policy expiry enforced at authorize/consume. **Test:** policy expiry tests in PaymentManager/Registry suites. |
| timestamp | `AegoraRegistry.sol:200` (`anchorPolicy`) | Low | accepted | Policy anchoring rejects already-expired timestamps. **Test:** `test/unit/AegoraRegistry.t.sol` anchor/expiry cases. |
| timestamp | `AegoraRegistry.sol:217` (`setPolicyExpiry`) | Low | accepted | Same as anchorPolicy. **Test:** Registry policy expiry tests. |
| timestamp | `AegoraRegistry.sol:285` (`isPolicyActive`) | Low | accepted | Active policy view for downstream modules. **Test:** Registry + PaymentManager integration paths. |
| timestamp | `Aegora7702Executor.sol:114` (`setSessionKey`) | Low | accepted | Session key validity window bounded by `validAfter`/`validUntil`. **Test:** `test_invalidWindowReverts` patterns in `Aegora7702Executor.t.sol`. |
| timestamp | `Aegora7702Executor.sol:180` (`_validateSessionCall`) | Low | accepted | Same session window enforcement at execution. **Test:** `test_sessionOutsideWindowReverts` in `Aegora7702Executor.t.sol`. |
| timestamp | `AegoraEscrowHook.sol:113` (`onSettled`) | Low | accepted | Escrow deadline must be in the future at funding. **Test:** `test/unit/AegoraEscrowHook.t.sol` (past deadline revert). |
| timestamp | `AegoraEscrowHook.sol:140` (`submitDeliverable`) | Low | accepted | Deliverable submission allowed until deadline. **Test:** Escrow hook submit tests. |
| timestamp | `AegoraEscrowHook.sol:193-195` (`refundExpired`) | Low | accepted | Refund only after deadline (+ grace for Submitted). **Test:** escrow refund/expiry tests in `AegoraEscrowHook.t.sol`. |

## Informational findings (by detector)

| Detector | Decision | Notes |
| --- | --- | --- |
| assembly | accepted | ERC-7201 namespaced storage slot (`Aegora7702Executor._s`) and tightly scoped calldata length read (`AegoraPolicyModule._decodeSingle`). **Tests:** `test_storageSlotMatchesErc7201Formula`; policy module unit tests. |
| cyclomatic-complexity | accepted | Expected branching in `_checkLive`, `_validateSessionCall`, and `preCheck` policy enforcement; no change without spec refactor. |
| low-level-calls | accepted | Same rationale as `arbitrary-send-eth` on `Aegora7702Executor._call`; covered by the inline disable on that line. |
| missing-inheritance | accepted | `IAegoraSpendVault` is a capability marker (`version()` only); `AegoraSpendVault` implements the vault surface via concrete API and tests. No extra safety from inheriting the marker. |
