import { readFileSync, writeFileSync, mkdirSync, existsSync } from "node:fs";
import path from "node:path";

const names = [
  "AegoraRegistry",
  "AegoraPaymentManager",
  "AegoraSpendVault",
  "MockERC20",
];
const outDir = path.resolve("artifacts-export");
mkdirSync(outDir, { recursive: true });

for (const name of names) {
  const artifactPath =
    name === "MockERC20"
      ? path.resolve("artifacts/contracts/test/MockERC20.sol/MockERC20.json")
      : path.resolve(`artifacts/contracts/${name}.sol/${name}.json`);

  if (!existsSync(artifactPath)) {
    console.error(
      `Missing artifact for ${name} at ${artifactPath}. Run npm run compile first.`,
    );
    process.exit(1);
  }

  const artifact = JSON.parse(readFileSync(artifactPath, "utf8"));
  const exportBody = {
    contractName: name,
    sourceName: artifact.sourceName,
    abi: artifact.abi,
    bytecode: artifact.bytecode,
    deployedBytecode: artifact.deployedBytecode,
    exportedAt: new Date().toISOString(),
  };
  const outPath = path.join(outDir, `${name}.json`);
  writeFileSync(outPath, `${JSON.stringify(exportBody, null, 2)}\n`);
  console.log(`Exported ${outPath}`);

  const abiOutPath = path.join(outDir, `${name}.abi.json`);
  writeFileSync(
    abiOutPath,
    `${JSON.stringify({ contractName: name, abi: artifact.abi }, null, 2)}\n`,
  );
  console.log(`Exported ${abiOutPath}`);
}
