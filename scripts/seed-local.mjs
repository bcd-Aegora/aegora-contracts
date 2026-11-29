import hre from "hardhat";
import { readFileSync } from "node:fs";
import path from "node:path";

async function main() {
  const manifestPath = path.resolve(
    process.env.AEGORA_MANIFEST_PATH ?? "deployments/hardhat-31337.json",
  );
  const manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
  const [deployer] = await hre.ethers.getSigners();
  const signers = await hre.ethers.getSigners();

  const signerFor = async (address) => {
    if (!address) throw new Error("Missing role address in manifest");
    const signer = signers.find(
      (item) => item.address.toLowerCase() === address.toLowerCase(),
    );
    if (signer) return signer;
    return hre.ethers.getSigner(address);
  };

  const operator = await signerFor(
    manifest.roles.AegoraRegistry.REGISTRAR_ROLE,
  );
  const fundManager = await signerFor(
    manifest.roles.AegoraSpendVault.FUND_MANAGER_ROLE,
  );
  const settlementSigner = await signerFor(
    manifest.roles.AegoraSpendVault.EXECUTOR_ROLE,
  );

  const Registry = await hre.ethers.getContractFactory("AegoraRegistry");
  const registry = Registry.attach(manifest.contracts.AegoraRegistry);
  const Manager = await hre.ethers.getContractFactory("AegoraPaymentManager");
  const manager = Manager.attach(manifest.contracts.AegoraPaymentManager);
  const Vault = await hre.ethers.getContractFactory("AegoraSpendVault");
  const vault = Vault.attach(manifest.contracts.AegoraSpendVault);
  const Asset = await hre.ethers.getContractFactory("MockERC20");
  const asset = Asset.attach(manifest.contracts.MockERC20);

  const agentId = hre.ethers.id("demo-agent-1");
  const providerId = hre.ethers.id("demo-provider-1");
  const policyHash = hre.ethers.id("demo-policy-v1");
  const payTo = signers[5]?.address ?? deployer.address;
  const amount = 1_000n;
  const metadataHash = hre.ethers.id("demo-metadata");
  const rows = [];

  const agent = await registry.getAgent(agentId);
  if (agent.status === 0n) {
    const tx = await registry
      .connect(operator)
      .registerAgent(agentId, amount, metadataHash);
    await tx.wait();
    rows.push(["registry", "AegoraRegistry", "registerAgent", tx.hash]);
  } else {
    rows.push([
      "registry",
      "AegoraRegistry",
      "registerAgent",
      "skipped: agent already exists",
    ]);
  }

  const provider = await registry.getProvider(providerId);
  if (provider.status === 0n) {
    const tx = await registry
      .connect(operator)
      .registerProvider(providerId, payTo, metadataHash);
    await tx.wait();
    rows.push(["registry", "AegoraRegistry", "registerProvider", tx.hash]);
  } else {
    rows.push([
      "registry",
      "AegoraRegistry",
      "registerProvider",
      "skipped: provider already exists",
    ]);
  }

  const policy = await registry.getPolicy(agentId);
  if (!policy.exists) {
    const tx = await registry
      .connect(operator)
      .anchorPolicy(agentId, policyHash, 1);
    await tx.wait();
    rows.push(["registry", "AegoraRegistry", "anchorPolicy", tx.hash]);
  } else {
    rows.push([
      "registry",
      "AegoraRegistry",
      "anchorPolicy",
      "skipped: policy already exists",
    ]);
  }

  const mintTx = await asset.connect(deployer).mint(deployer.address, amount);
  await mintTx.wait();
  rows.push(["funding", "MockERC20", "mint", mintTx.hash]);

  const approveTx = await asset
    .connect(deployer)
    .approve(await vault.getAddress(), amount);
  await approveTx.wait();
  rows.push(["funding", "MockERC20", "approve", approveTx.hash]);

  const depositTx = await vault.connect(deployer).deposit(agentId, amount);
  await depositTx.wait();
  rows.push(["vault", "AegoraSpendVault", "deposit", depositTx.hash]);

  const spentToday = await vault.spentToday(agentId);
  const limitTx = await vault
    .connect(fundManager)
    .setDailyLimit(agentId, spentToday + amount);
  await limitTx.wait();
  rows.push(["vault", "AegoraSpendVault", "setDailyLimit", limitTx.hash]);

  const paymentId = hre.ethers.id(`demo-payment-${await timeLatest()}`);
  const authorizeTx = await manager
    .connect(operator)
    .authorize(
      paymentId,
      agentId,
      providerId,
      payTo,
      await asset.getAddress(),
      amount,
      policyHash,
      1,
      hre.ethers.ZeroHash,
      (await hre.ethers.provider.getBlock("latest")).timestamp + 3600,
    );
  await authorizeTx.wait();
  rows.push([
    "authorization",
    "AegoraPaymentManager",
    "authorize",
    authorizeTx.hash,
  ]);

  const executeTx = await vault
    .connect(settlementSigner)
    .executePayment(paymentId, agentId, payTo, amount);
  await executeTx.wait();
  rows.push([
    "settlement",
    "AegoraSpendVault",
    "executePayment",
    executeTx.hash,
  ]);

  const receiptHash = hre.ethers.id(`demo-receipt-${paymentId}`);
  if (!(await registry.receiptExists(paymentId))) {
    const receiptTx = await registry
      .connect(operator)
      .anchorReceipt(paymentId, receiptHash);
    await receiptTx.wait();
    rows.push([
      "evidence",
      "AegoraRegistry",
      "anchorReceipt",
      receiptTx.hash,
    ]);
  } else {
    rows.push([
      "evidence",
      "AegoraRegistry",
      "anchorReceipt",
      "skipped: receipt key already exists",
    ]);
  }

  console.log(`\nReceipt key: ${paymentId}`);
  console.log(`Receipt hash: ${receiptHash}`);
  console.log("\nSeed table");
  console.table(rows, ["0", "1", "2", "3"]);

  console.log("\nFinal balances");
  console.table({
    VaultTokenBalance: await asset.balanceOf(await vault.getAddress()),
    PayToTokenBalance: await asset.balanceOf(payTo),
    AgentVaultBalance: await vault.balanceOf(agentId),
    AgentSpentToday: await vault.spentToday(agentId),
  });
}

async function timeLatest() {
  return (await hre.ethers.provider.getBlock("latest")).timestamp;
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
