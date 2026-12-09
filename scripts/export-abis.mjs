#!/usr/bin/env node
// Exports Protocol V2 ABIs from Foundry artifacts. Deterministic: no timestamps, stable key order.
import { readFileSync, writeFileSync, mkdirSync, existsSync } from "node:fs";
import { createHash } from "node:crypto";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outDir = join(root, "out");
const exportDir = join(root, "artifacts-export", "v2");

const CONTRACTS = [
  "AegoraRegistry",
  "AegoraEvidenceRegistry",
  "AegoraPaymentManager",
  "AegoraSpendVault",
  "AegoraEscrowHook",
  "Aegora7702Executor",
  "AegoraPolicyModule",
];

const SOURCE_PATH = {
  AegoraRegistry: "src/AegoraRegistry.sol",
  AegoraEvidenceRegistry: "src/AegoraEvidenceRegistry.sol",
  AegoraPaymentManager: "src/AegoraPaymentManager.sol",
  AegoraSpendVault: "src/AegoraSpendVault.sol",
  AegoraEscrowHook: "src/hooks/AegoraEscrowHook.sol",
  Aegora7702Executor: "src/accounts/Aegora7702Executor.sol",
  AegoraPolicyModule: "src/modules/AegoraPolicyModule.sol",
};

function stableStringify(value) {
  return JSON.stringify(value, null, 2) + "\n";
}

function main() {
  if (!existsSync(outDir)) {
    console.error("out/ not found. Run `forge build` first.");
    process.exit(1);
  }
  mkdirSync(exportDir, { recursive: true });

  const manifest = { schemaVersion: 2, solc: "0.8.28", contracts: {} };

  for (const name of CONTRACTS) {
    const artifactPath = join(outDir, `${name}.sol`, `${name}.json`);
    if (!existsSync(artifactPath)) {
      console.error(`missing artifact: ${artifactPath}`);
      process.exit(1);
    }
    const artifact = JSON.parse(readFileSync(artifactPath, "utf8"));
    const abi = artifact.abi;
    if (!Array.isArray(abi)) {
      console.error(`artifact ${name} has no abi array`);
      process.exit(1);
    }
    const text = stableStringify(abi);
    writeFileSync(join(exportDir, `${name}.abi.json`), text);
    manifest.contracts[name] = {
      source: SOURCE_PATH[name],
      abiSha256: createHash("sha256").update(text).digest("hex"),
    };
  }

  writeFileSync(join(exportDir, "manifest.json"), stableStringify(manifest));
  console.log(`exported ${CONTRACTS.length} ABIs to artifacts-export/v2/`);
}

main();