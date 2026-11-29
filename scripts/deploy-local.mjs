import hre from "hardhat";
import { writeFileSync, mkdirSync } from "node:fs";
import path from "node:path";

async function main() {
  const signers = await hre.ethers.getSigners();
  const [deployer, signer1, signer2, signer3, signer4] = signers;

  const operator = process.env.OPERATOR_ADDRESS ?? signer1.address;
  const settlementSigner =
    process.env.SETTLEMENT_SIGNER_ADDRESS ?? signer2.address;
  const fundManager = process.env.FUND_MANAGER_ADDRESS ?? signer3.address;
  const pauser = process.env.PAUSER_ADDRESS ?? signer4.address;

  for (const [name, address] of Object.entries({
    OPERATOR_ADDRESS: operator,
    SETTLEMENT_SIGNER_ADDRESS: settlementSigner,
    FUND_MANAGER_ADDRESS: fundManager,
    PAUSER_ADDRESS: pauser,
  })) {
    if (!hre.ethers.isAddress(address)) {
      throw new Error(`${name} is not a valid address`);
    }
  }

  console.log(`Deploying with ${deployer.address}`);

  const MockERC20 = await hre.ethers.getContractFactory("MockERC20");
  const settlementAsset = await MockERC20.deploy("Mock USDC", "mUSDC");
  await settlementAsset.waitForDeployment();

  const Registry = await hre.ethers.getContractFactory("AegoraRegistry");
  const registry = await Registry.deploy(deployer.address);
  await registry.waitForDeployment();

  const PaymentManager = await hre.ethers.getContractFactory(
    "AegoraPaymentManager",
  );
  const paymentManager = await PaymentManager.deploy(
    deployer.address,
    await registry.getAddress(),
    await settlementAsset.getAddress(),
  );
  await paymentManager.waitForDeployment();

  const SpendVault = await hre.ethers.getContractFactory("AegoraSpendVault");
  const spendVault = await SpendVault.deploy(
    deployer.address,
    await paymentManager.getAddress(),
    await registry.getAddress(),
  );
  await spendVault.waitForDeployment();

  const registryAddress = await registry.getAddress();
  const paymentManagerAddress = await paymentManager.getAddress();
  const vaultAddress = await spendVault.getAddress();
  const settlementAssetAddress = await settlementAsset.getAddress();

  const registrarRole = await registry.REGISTRAR_ROLE();
  const registryPauserRole = await registry.PAUSER_ROLE();
  const authorizerRole = await paymentManager.AUTHORIZER_ROLE();
  const settlerRole = await paymentManager.SETTLER_ROLE();
  const paymentPauserRole = await paymentManager.PAUSER_ROLE();
  const executorRole = await spendVault.EXECUTOR_ROLE();
  const fundManagerRole = await spendVault.FUND_MANAGER_ROLE();
  const vaultPauserRole = await spendVault.PAUSER_ROLE();

  await (await registry.grantRole(registrarRole, operator)).wait();
  await (await registry.grantRole(registryPauserRole, pauser)).wait();
  await (await paymentManager.grantRole(authorizerRole, operator)).wait();
  await (await paymentManager.grantRole(settlerRole, vaultAddress)).wait();
  await (await paymentManager.grantRole(paymentPauserRole, pauser)).wait();
  await (await spendVault.grantRole(executorRole, settlementSigner)).wait();
  await (await spendVault.grantRole(fundManagerRole, fundManager)).wait();
  await (await spendVault.grantRole(vaultPauserRole, pauser)).wait();

  await (await registry.revokeRole(registrarRole, deployer.address)).wait();
  await (await registry.revokeRole(registryPauserRole, deployer.address)).wait();
  await (await paymentManager.revokeRole(authorizerRole, deployer.address)).wait();
  await (await paymentManager.revokeRole(settlerRole, deployer.address)).wait();
  await (await paymentManager.revokeRole(paymentPauserRole, deployer.address)).wait();

  const network = await hre.ethers.provider.getNetwork();
  const assetDeployment = await settlementAsset.deploymentTransaction().wait();
  const registryDeployment = await registry.deploymentTransaction().wait();
  const paymentDeployment = await paymentManager.deploymentTransaction().wait();
  const vaultDeployment = await spendVault.deploymentTransaction().wait();

  const manifest = {
    chainId: Number(network.chainId),
    deployer: deployer.address,
    contracts: {
      AegoraRegistry: registryAddress,
      AegoraPaymentManager: paymentManagerAddress,
      MockERC20: settlementAssetAddress,
      AegoraSpendVault: vaultAddress,
    },
    deployedAt: new Date().toISOString(),
    schemaVersion: 1,
    networkName: network.name === "unknown" ? "hardhat" : network.name,
    settlementAsset: settlementAssetAddress,
    deploymentBlocks: {
      AegoraRegistry: registryDeployment.blockNumber,
      AegoraPaymentManager: paymentDeployment.blockNumber,
      MockERC20: assetDeployment.blockNumber,
      AegoraSpendVault: vaultDeployment.blockNumber,
    },
    deploymentTransactions: {
      AegoraRegistry: registryDeployment.hash,
      AegoraPaymentManager: paymentDeployment.hash,
      MockERC20: assetDeployment.hash,
      AegoraSpendVault: vaultDeployment.hash,
    },
    roles: {
      AegoraRegistry: {
        DEFAULT_ADMIN_ROLE: deployer.address,
        REGISTRAR_ROLE: operator,
        PAUSER_ROLE: pauser,
      },
      AegoraPaymentManager: {
        DEFAULT_ADMIN_ROLE: deployer.address,
        AUTHORIZER_ROLE: operator,
        SETTLER_ROLE: vaultAddress,
        PAUSER_ROLE: pauser,
      },
      AegoraSpendVault: {
        DEFAULT_ADMIN_ROLE: deployer.address,
        EXECUTOR_ROLE: settlementSigner,
        FUND_MANAGER_ROLE: fundManager,
        PAUSER_ROLE: pauser,
      },
    },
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
  AEGORA_SPEND_VAULT_ADDRESS=${manifest.contracts.AegoraSpendVault}
  SETTLEMENT_ASSET_ADDRESS=${manifest.contracts.MockERC20}
  EVIDENCE_ANCHOR_MODE=rpc
  EVIDENCE_REGISTRAR_PRIVATE_KEY=<Hardhat account #0 private key>
`);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
