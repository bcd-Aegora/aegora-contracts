import hre from "hardhat";
import { readFileSync, existsSync } from "node:fs";
import path from "node:path";

const manifestPath = path.resolve(
  process.env.AEGORA_MANIFEST_PATH ?? "deployments/hardhat-31337.json",
);
let failed = false;

async function check(name, fn) {
  try {
    await fn();
    console.log(`PASS ${name}`);
  } catch (error) {
    failed = true;
    console.log(
      `FAIL ${name}: ${error instanceof Error ? error.message : String(error)}`,
    );
  }
}

async function main() {
  if (!existsSync(manifestPath))
    throw new Error(`Manifest not found: ${manifestPath}`);
  const manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
  const { contracts, settlementAsset, deployer, roles } = manifest;

  for (const [name, address] of Object.entries(contracts)) {
    await check(`${name} has code`, async () => {
      const code = await hre.ethers.provider.getCode(address);
      if (code === "0x") throw new Error(`No code at ${address}`);
    });
  }

  const Manager = await hre.ethers.getContractFactory("AegoraPaymentManager");
  const manager = Manager.attach(contracts.AegoraPaymentManager);
  const Vault = await hre.ethers.getContractFactory("AegoraSpendVault");
  const vault = Vault.attach(contracts.AegoraSpendVault);
  const Registry = await hre.ethers.getContractFactory("AegoraRegistry");
  const registry = Registry.attach(contracts.AegoraRegistry);

  await check("PaymentManager.registry", async () => {
    if (
      (await manager.registry()).toLowerCase() !==
      contracts.AegoraRegistry.toLowerCase()
    )
      throw new Error("Registry mismatch");
  });
  await check("PaymentManager.settlementAsset", async () => {
    if (
      (await manager.settlementAsset()).toLowerCase() !==
      settlementAsset.toLowerCase()
    )
      throw new Error("Settlement asset mismatch");
  });
  await check("Vault.paymentManager", async () => {
    if (
      (await vault.paymentManager()).toLowerCase() !==
      contracts.AegoraPaymentManager.toLowerCase()
    )
      throw new Error("PaymentManager mismatch");
  });
  await check("Vault.registry", async () => {
    if (
      (await vault.registry()).toLowerCase() !==
      contracts.AegoraRegistry.toLowerCase()
    )
      throw new Error("Registry mismatch");
  });
  await check("Vault.settlementAsset", async () => {
    if (
      (await vault.settlementAsset()).toLowerCase() !==
      settlementAsset.toLowerCase()
    )
      throw new Error("Settlement asset mismatch");
  });

  await check("Registry role holders match manifest", async () => {
    for (const [roleName, holder] of Object.entries(roles.AegoraRegistry)) {
      const role =
        roleName === "DEFAULT_ADMIN_ROLE"
          ? await registry.DEFAULT_ADMIN_ROLE()
          : await registry[roleName]();
      if (!(await registry.hasRole(role, holder)))
        throw new Error(`${roleName} missing ${holder}`);
    }
  });
  await check("PaymentManager role holders match manifest", async () => {
    for (const [roleName, holder] of Object.entries(
      roles.AegoraPaymentManager,
    )) {
      const role =
        roleName === "DEFAULT_ADMIN_ROLE"
          ? await manager.DEFAULT_ADMIN_ROLE()
          : await manager[roleName]();
      if (!(await manager.hasRole(role, holder)))
        throw new Error(`${roleName} missing ${holder}`);
    }
  });
  await check("Vault role holders match manifest", async () => {
    for (const [roleName, holder] of Object.entries(roles.AegoraSpendVault)) {
      const role =
        roleName === "DEFAULT_ADMIN_ROLE"
          ? await vault.DEFAULT_ADMIN_ROLE()
          : await vault[roleName]();
      if (!(await vault.hasRole(role, holder)))
        throw new Error(`${roleName} missing ${holder}`);
    }
  });

  await check("Deployer has no registry operational role", async () => {
    if (await registry.hasRole(await registry.REGISTRAR_ROLE(), deployer))
      throw new Error("Deployer has REGISTRAR_ROLE");
    if (await registry.hasRole(await registry.PAUSER_ROLE(), deployer))
      throw new Error("Deployer has PAUSER_ROLE");
  });
  await check("Deployer has no PaymentManager operational role", async () => {
    if (await manager.hasRole(await manager.AUTHORIZER_ROLE(), deployer))
      throw new Error("Deployer has AUTHORIZER_ROLE");
    if (await manager.hasRole(await manager.SETTLER_ROLE(), deployer))
      throw new Error("Deployer has SETTLER_ROLE");
    if (await manager.hasRole(await manager.PAUSER_ROLE(), deployer))
      throw new Error("Deployer has PAUSER_ROLE");
  });
  await check("Deployer has no Vault operational role", async () => {
    if (await vault.hasRole(await vault.EXECUTOR_ROLE(), deployer))
      throw new Error("Deployer has EXECUTOR_ROLE");
    if (await vault.hasRole(await vault.FUND_MANAGER_ROLE(), deployer))
      throw new Error("Deployer has FUND_MANAGER_ROLE");
    if (await vault.hasRole(await vault.PAUSER_ROLE(), deployer))
      throw new Error("Deployer has PAUSER_ROLE");
  });

  await check("Only Vault holds PaymentManager SETTLER_ROLE", async () => {
    const role = await manager.SETTLER_ROLE();
    if (!(await manager.hasRole(role, contracts.AegoraSpendVault))) {
      throw new Error("Vault does not hold SETTLER_ROLE");
    }

    const signers = await hre.ethers.getSigners();
    for (const signer of signers) {
      if (
        signer.address.toLowerCase() !==
          contracts.AegoraSpendVault.toLowerCase() &&
        (await manager.hasRole(role, signer.address))
      ) {
        throw new Error(`Unexpected SETTLER holder ${signer.address}`);
      }
    }
  });

  if (failed) process.exitCode = 1;
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
