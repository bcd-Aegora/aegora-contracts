import hre from "hardhat";
import { writeFileSync, mkdirSync } from "node:fs";
import path from "node:path";

async function main() {
  const [deployer] = await hre.ethers.getSigners();
  console.log(`Deploying with ${deployer.address}`);

  const Registry = await hre.ethers.getContractFactory("AegoraRegistry");
  const registry = await Registry.deploy(deployer.address);
  await registry.waitForDeployment();

  const PaymentManager = await hre.ethers.getContractFactory("AegoraPaymentManager");
  const paymentManager = await PaymentManager.deploy(deployer.address);
  await paymentManager.waitForDeployment();

  const network = await hre.ethers.provider.getNetwork();
  const manifest = {
    chainId: Number(network.chainId),
    deployer: deployer.address,
    contracts: {
      AegoraRegistry: await registry.getAddress(),
      AegoraPaymentManager: await paymentManager.getAddress(),
    },
    deployedAt: new Date().toISOString(),
  };

  const outDir = path.resolve("deployments");
  mkdirSync(outDir, { recursive: true });
  const outPath = path.join(outDir, `hardhat-${manifest.chainId}.json`);
  writeFileSync(outPath, `${JSON.stringify(manifest, null, 2)}\n`);
  console.log(JSON.stringify(manifest, null, 2));
  console.log(`Wrote ${outPath}`);
  console.log(`
Backend local evidence (.env) — or run: npm run demo:env:hardhat in aegora-backend
  BLOCKCHAIN_RPC_URL=http://127.0.0.1:8545
  CHAIN_ID=${manifest.chainId}
  AEGORA_REGISTRY_ADDRESS=${manifest.contracts.AegoraRegistry}
  AEGORA_PAYMENT_MANAGER_ADDRESS=${manifest.contracts.AegoraPaymentManager}
  EVIDENCE_ANCHOR_MODE=rpc
  EVIDENCE_REGISTRAR_PRIVATE_KEY=<Hardhat account #0 private key>
`);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
