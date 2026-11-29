import { expect } from "chai";
import { ethers } from "hardhat";
import { time } from "@nomicfoundation/hardhat-network-helpers";

const agentId = ethers.id("vault-agent");
const agentId2 = ethers.id("vault-agent-2");
const providerId = ethers.id("vault-provider");
const policyHash = ethers.id("policy-v1");
const metadataHash = ethers.id("metadata");

async function setup(assetContractName = "MockERC20") {
  const [
    admin,
    authorizer,
    executor,
    fundManager,
    pauser,
    stranger,
    payTo,
    registrar,
  ] = await ethers.getSigners();

  const Registry = await ethers.getContractFactory("AegoraRegistry");
  const registry = await Registry.deploy(admin.address);
  await registry.waitForDeployment();

  const Asset = await ethers.getContractFactory(assetContractName);
  const asset =
    assetContractName === "MockERC20"
      ? await Asset.deploy("Mock USDC", "mUSDC")
      : await Asset.deploy();
  await asset.waitForDeployment();

  const Manager = await ethers.getContractFactory("AegoraPaymentManager");
  const manager = await Manager.deploy(
    admin.address,
    await registry.getAddress(),
    await asset.getAddress(),
  );
  await manager.waitForDeployment();

  const Vault = await ethers.getContractFactory("AegoraSpendVault");
  const vault = await Vault.deploy(
    admin.address,
    await manager.getAddress(),
    await registry.getAddress(),
  );
  await vault.waitForDeployment();

  await registry.grantRole(await registry.REGISTRAR_ROLE(), registrar.address);
  await registry
    .connect(registrar)
    .registerAgent(agentId, 100_000n, metadataHash);
  await registry
    .connect(registrar)
    .registerProvider(providerId, payTo.address, metadataHash);
  await registry.connect(registrar).anchorPolicy(agentId, policyHash, 1);

  await manager.grantRole(await manager.AUTHORIZER_ROLE(), authorizer.address);
  await manager.grantRole(
    await manager.SETTLER_ROLE(),
    await vault.getAddress(),
  );

  await vault.grantRole(await vault.EXECUTOR_ROLE(), executor.address);
  await vault.grantRole(await vault.FUND_MANAGER_ROLE(), fundManager.address);
  await vault.grantRole(await vault.PAUSER_ROLE(), pauser.address);

  return {
    admin,
    authorizer,
    executor,
    fundManager,
    pauser,
    stranger,
    payTo,
    registrar,
    registry,
    asset,
    manager,
    vault,
  };
}

async function mintAndDeposit(
  fixture: any,
  amount: bigint,
  from = fixture.admin,
  id = agentId,
) {
  await fixture.asset.mint(from.address, amount);
  await fixture.asset
    .connect(from)
    .approve(await fixture.vault.getAddress(), amount);
  await fixture.vault.connect(from).deposit(id, amount);
}

async function authorize(
  fixture: any,
  paymentId: string,
  amount: bigint,
  overrides: any = {},
) {
  const expiresAt = overrides.expiresAt ?? (await time.latest()) + 3600;
  return fixture.manager
    .connect(fixture.authorizer)
    .authorize(
      paymentId,
      overrides.agentId ?? agentId,
      overrides.providerId ?? providerId,
      overrides.payTo ?? fixture.payTo.address,
      await fixture.asset.getAddress(),
      amount,
      overrides.policyHash ?? policyHash,
      overrides.policyVersion ?? 1,
      ethers.ZeroHash,
      expiresAt,
    );
}

describe("AegoraSpendVault", () => {
  it("MockERC20 uses 6 decimals", async () => {
    const f = await setup();
    expect(await f.asset.decimals()).to.equal(6);
  });

  it("deposit success moves tokens, updates balance and emits event", async () => {
    const f = await setup();
    await f.asset.mint(f.admin.address, 1_000n);
    await f.asset.connect(f.admin).approve(await f.vault.getAddress(), 1_000n);
    await expect(f.vault.deposit(agentId, 1_000n))
      .to.emit(f.vault, "Deposited")
      .withArgs(agentId, f.admin.address, 1_000n);
    expect(await f.vault.balanceOf(agentId)).to.equal(1_000n);
    expect(await f.asset.balanceOf(await f.vault.getAddress())).to.equal(
      1_000n,
    );
  });

  it("deposit amount 0 reverts", async () => {
    const f = await setup();
    await expect(f.vault.deposit(agentId, 0n)).to.be.revertedWithCustomError(
      f.vault,
      "ZeroAmount",
    );
  });

  it("deposit unknown agent reverts", async () => {
    const f = await setup();
    await expect(
      f.vault.deposit(ethers.id("unknown"), 1n),
    ).to.be.revertedWithCustomError(f.vault, "AgentDoesNotExist");
  });

  it("deposit reverts when vault is paused", async () => {
    const f = await setup();
    await f.vault.connect(f.pauser).pause();
    await expect(f.vault.deposit(agentId, 1n)).to.be.revertedWithCustomError(
      f.vault,
      "EnforcedPause",
    );
  });

  it("deposit reverts without allowance", async () => {
    const f = await setup();
    await f.asset.mint(f.admin.address, 100n);
    await expect(f.vault.deposit(agentId, 100n)).to.be.revertedWithCustomError(
      f.asset,
      "ERC20InsufficientAllowance",
    );
  });

  it("fee-on-transfer mock credits only amount actually received", async () => {
    const f = await setup("FeeOnTransferToken");
    await f.registry
      .connect(f.registrar)
      .registerAgent(agentId2, 100_000n, metadataHash);
    await f.asset.mint(f.admin.address, 1_000n);
    await f.asset.connect(f.admin).approve(await f.vault.getAddress(), 1_000n);
    await f.vault.deposit(agentId, 1_000n);
    expect(await f.vault.balanceOf(agentId)).to.equal(990n);
    expect(await f.asset.balanceOf(await f.vault.getAddress())).to.equal(990n);
  });

  it("setDailyLimit is restricted to FUND_MANAGER", async () => {
    const f = await setup();
    await expect(
      f.vault.connect(f.stranger).setDailyLimit(agentId, 100n),
    ).to.be.revertedWithCustomError(
      f.vault,
      "AccessControlUnauthorizedAccount",
    );
  });

  it("setDailyLimit emits event", async () => {
    const f = await setup();
    await expect(f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n))
      .to.emit(f.vault, "DailyLimitSet")
      .withArgs(agentId, 100n);
  });

  it("default limit is 0 and executePayment reverts DailyLimitExceeded", async () => {
    const f = await setup();
    await mintAndDeposit(f, 100n);
    const pid = ethers.id("no-limit");
    await authorize(f, pid, 1n);
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(pid, agentId, f.payTo.address, 1n),
    ).to.be.revertedWithCustomError(f.vault, "DailyLimitExceeded");
  });

  it("setDailyLimit unknown agent reverts", async () => {
    const f = await setup();
    await expect(
      f.vault.connect(f.fundManager).setDailyLimit(ethers.id("unknown"), 100n),
    ).to.be.revertedWithCustomError(f.vault, "AgentDoesNotExist");
  });

  it("executePayment happy path updates balances, spent and emits event", async () => {
    const f = await setup();
    await mintAndDeposit(f, 1_000n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 1_000n);
    const pid = ethers.id("happy");
    await authorize(f, pid, 400n);
    const day = Math.floor((await time.latest()) / 86400);
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(pid, agentId, f.payTo.address, 400n),
    )
      .to.emit(f.vault, "PaymentExecuted")
      .withArgs(pid, agentId, f.payTo.address, 400n, day);
    expect(await f.asset.balanceOf(f.payTo.address)).to.equal(400n);
    expect(await f.asset.balanceOf(await f.vault.getAddress())).to.equal(600n);
    expect(await f.vault.balanceOf(agentId)).to.equal(600n);
    expect(await f.vault.spentToday(agentId)).to.equal(400n);
  });

  it("executePayment is restricted to EXECUTOR", async () => {
    const f = await setup();
    await expect(
      f.vault
        .connect(f.stranger)
        .executePayment(ethers.id("p"), agentId, f.payTo.address, 1n),
    ).to.be.revertedWithCustomError(
      f.vault,
      "AccessControlUnauthorizedAccount",
    );
  });

  it("executePayment reverts when paused", async () => {
    const f = await setup();
    await f.vault.connect(f.pauser).pause();
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(ethers.id("p"), agentId, f.payTo.address, 1n),
    ).to.be.revertedWithCustomError(f.vault, "EnforcedPause");
  });

  it("executePayment amount 0 reverts", async () => {
    const f = await setup();
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(ethers.id("p"), agentId, f.payTo.address, 0n),
    ).to.be.revertedWithCustomError(f.vault, "ZeroAmount");
  });

  it("executePayment greater than agent balance reverts", async () => {
    const f = await setup();
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(ethers.id("p"), agentId, f.payTo.address, 1n),
    ).to.be.revertedWithCustomError(f.vault, "InsufficientBalance");
  });

  it("revokeAgent is restricted to PAUSER_ROLE", async () => {
    const f = await setup();
    await expect(
      f.vault.connect(f.stranger).revokeAgent(agentId),
    ).to.be.revertedWithCustomError(
      f.vault,
      "AccessControlUnauthorizedAccount",
    );
  });

  it("revokeAgent rejects the zero agent id", async () => {
    const f = await setup();
    await expect(
      f.vault.connect(f.pauser).revokeAgent(ethers.ZeroHash),
    ).to.be.revertedWithCustomError(f.vault, "ZeroAgent");
  });

  it("revokeAgent rejects an agent not registered in the Registry", async () => {
    const f = await setup();
    await expect(
      f.vault.connect(f.pauser).revokeAgent(ethers.id("unknown-agent")),
    ).to.be.revertedWithCustomError(f.vault, "AgentDoesNotExist");
  });

  it("revokeAgent emits AgentRevoked and sets isAgentRevoked", async () => {
    const f = await setup();
    await expect(f.vault.connect(f.pauser).revokeAgent(agentId))
      .to.emit(f.vault, "AgentRevoked")
      .withArgs(agentId);
    expect(await f.vault.isAgentRevoked(agentId)).to.equal(true);
  });

  it("revokeAgent rejects a second revocation", async () => {
    const f = await setup();
    await f.vault.connect(f.pauser).revokeAgent(agentId);
    await expect(
      f.vault.connect(f.pauser).revokeAgent(agentId),
    ).to.be.revertedWithCustomError(f.vault, "AgentAlreadyRevoked");
  });

  it("executePayment rejects a vault-revoked active agent and rolls back state", async () => {
    const f = await setup();
    await mintAndDeposit(f, 100n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    const paymentId = ethers.id("vault-revoked-agent");
    await authorize(f, paymentId, 10n);
    await f.vault.connect(f.pauser).revokeAgent(agentId);

    expect((await f.registry.getAgent(agentId)).status).to.equal(1);
    const recipientBefore = await f.asset.balanceOf(f.payTo.address);
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(paymentId, agentId, f.payTo.address, 10n),
    ).to.be.revertedWithCustomError(f.vault, "AgentRevokedInVault");
    expect(await f.vault.balanceOf(agentId)).to.equal(100n);
    expect(await f.vault.spentToday(agentId)).to.equal(0n);
    expect(await f.asset.balanceOf(f.payTo.address)).to.equal(recipientBefore);
  });

  it("deposit rejects a vault-revoked agent", async () => {
    const f = await setup();
    await f.vault.connect(f.pauser).revokeAgent(agentId);
    await f.asset.mint(f.admin.address, 10n);
    await f.asset.connect(f.admin).approve(await f.vault.getAddress(), 10n);
    await expect(
      f.vault.deposit(agentId, 10n),
    ).to.be.revertedWithCustomError(f.vault, "AgentRevokedInVault");
    expect(await f.vault.balanceOf(agentId)).to.equal(0n);
  });

  it("withdraw still works for a vault-revoked agent", async () => {
    const f = await setup();
    await mintAndDeposit(f, 100n);
    await f.vault.connect(f.pauser).revokeAgent(agentId);
    await expect(
      f.vault.connect(f.fundManager).withdraw(agentId, f.payTo.address, 40n),
    )
      .to.emit(f.vault, "Withdrawn")
      .withArgs(agentId, f.payTo.address, 40n);
    expect(await f.vault.balanceOf(agentId)).to.equal(60n);
  });

  it("setDailyLimit still works for a vault-revoked agent", async () => {
    const f = await setup();
    await f.vault.connect(f.pauser).revokeAgent(agentId);
    await expect(
      f.vault.connect(f.fundManager).setDailyLimit(agentId, 500n),
    )
      .to.emit(f.vault, "DailyLimitSet")
      .withArgs(agentId, 500n);
    expect(await f.vault.dailyLimitOf(agentId)).to.equal(500n);
  });

  it("revoking one agent does not affect another agent", async () => {
    const f = await setup();
    await f.registry
      .connect(f.registrar)
      .registerAgent(agentId2, 100_000n, metadataHash);
    await f.vault.connect(f.pauser).revokeAgent(agentId);

    expect(await f.vault.isAgentRevoked(agentId)).to.equal(true);
    expect(await f.vault.isAgentRevoked(agentId2)).to.equal(false);
    await mintAndDeposit(f, 10n, f.admin, agentId2);
    expect(await f.vault.balanceOf(agentId2)).to.equal(10n);
  });

  it("vault constructor reverts ZeroAdmin", async () => {
    const f = await setup();
    const Vault = await ethers.getContractFactory("AegoraSpendVault");
    await expect(
      Vault.deploy(
        ethers.ZeroAddress,
        await f.manager.getAddress(),
        await f.registry.getAddress(),
      ),
    ).to.be.revertedWithCustomError(Vault, "ZeroAdmin");
  });

  it("vault constructor reverts ZeroPaymentManager", async () => {
    const f = await setup();
    const Vault = await ethers.getContractFactory("AegoraSpendVault");
    await expect(
      Vault.deploy(
        f.admin.address,
        ethers.ZeroAddress,
        await f.registry.getAddress(),
      ),
    ).to.be.revertedWithCustomError(Vault, "ZeroPaymentManager");
  });

  it("vault constructor reverts ZeroRegistry", async () => {
    const f = await setup();
    const Vault = await ethers.getContractFactory("AegoraSpendVault");
    await expect(
      Vault.deploy(
        f.admin.address,
        await f.manager.getAddress(),
        ethers.ZeroAddress,
      ),
    ).to.be.revertedWithCustomError(Vault, "ZeroRegistry");
  });

  it("vault constructor grants the admin only DEFAULT_ADMIN_ROLE", async () => {
    const f = await setup();
    expect(await f.vault.hasRole(await f.vault.DEFAULT_ADMIN_ROLE(), f.admin.address))
      .to.equal(true);
    expect(await f.vault.hasRole(await f.vault.EXECUTOR_ROLE(), f.admin.address))
      .to.equal(false);
    expect(await f.vault.hasRole(await f.vault.FUND_MANAGER_ROLE(), f.admin.address))
      .to.equal(false);
    expect(await f.vault.hasRole(await f.vault.PAUSER_ROLE(), f.admin.address))
      .to.equal(false);
  });

  it("deposit with zero agent id reverts ZeroAgent", async () => {
    const f = await setup();
    await expect(
      f.vault.deposit(ethers.ZeroHash, 1n),
    ).to.be.revertedWithCustomError(f.vault, "ZeroAgent");
  });

  it("setDailyLimit with zero agent id reverts ZeroAgent", async () => {
    const f = await setup();
    await expect(
      f.vault.connect(f.fundManager).setDailyLimit(ethers.ZeroHash, 100n),
    ).to.be.revertedWithCustomError(f.vault, "ZeroAgent");
  });

  it("executePayment zero recipient is rejected by the PaymentManager", async () => {
    const f = await setup();
    await mintAndDeposit(f, 100n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    await authorize(f, ethers.id("zero-recipient"), 10n);
    const beforeVault = await f.vault.balanceOf(agentId);
    const beforeSpent = await f.vault.spentToday(agentId);
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(
          ethers.id("zero-recipient"),
          agentId,
          ethers.ZeroAddress,
          10n,
        ),
    ).to.be.revertedWith("PaymentManager: payTo mismatch");
    expect(await f.vault.balanceOf(agentId)).to.equal(beforeVault);
    expect(await f.vault.spentToday(agentId)).to.equal(beforeSpent);
  });

  it("executePayment exact remaining limit succeeds", async () => {
    const f = await setup();
    await mintAndDeposit(f, 100n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    await authorize(f, ethers.id("exact"), 100n);
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(ethers.id("exact"), agentId, f.payTo.address, 100n),
    ).to.emit(f.vault, "PaymentExecuted");
  });

  it("executePayment remaining + 1 reverts", async () => {
    const f = await setup();
    await mintAndDeposit(f, 101n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    await authorize(f, ethers.id("over"), 101n);
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(ethers.id("over"), agentId, f.payTo.address, 101n),
    ).to.be.revertedWithCustomError(f.vault, "DailyLimitExceeded");
  });

  it("two payments accumulate in the same UTC day", async () => {
    const f = await setup();
    await mintAndDeposit(f, 100n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    await authorize(f, ethers.id("day1"), 40n);
    await f.vault
      .connect(f.executor)
      .executePayment(ethers.id("day1"), agentId, f.payTo.address, 40n);
    await authorize(f, ethers.id("day2"), 60n);
    await f.vault
      .connect(f.executor)
      .executePayment(ethers.id("day2"), agentId, f.payTo.address, 60n);
    expect(await f.vault.spentToday(agentId)).to.equal(100n);
  });

  it("next UTC day resets spentToday and allows payment", async () => {
    const f = await setup();
    await mintAndDeposit(f, 100n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    await authorize(f, ethers.id("before"), 100n);
    await f.vault
      .connect(f.executor)
      .executePayment(ethers.id("before"), agentId, f.payTo.address, 100n);
    const now = await time.latest();
    const nextDay = (Math.floor(now / 86400) + 1) * 86400;
    await time.increaseTo(nextDay);
    expect(await f.vault.spentToday(agentId)).to.equal(0n);
    await mintAndDeposit(f, 100n);
    await authorize(f, ethers.id("after"), 100n);
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(ethers.id("after"), agentId, f.payTo.address, 100n),
    ).to.emit(f.vault, "PaymentExecuted");
  });

  it("full daily limit is available again immediately after the UTC boundary", async () => {
    const f = await setup();
    await mintAndDeposit(f, 200n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);

    const now = await time.latest();
    const nextDay = (Math.floor(now / 86400) + 1) * 86400;
    const beforeBoundaryPaymentId = ethers.id("boundary-before");
    await authorize(f, beforeBoundaryPaymentId, 100n, {
      expiresAt: nextDay + 3600,
    });
    await time.setNextBlockTimestamp(nextDay - 1);
    await f.vault
      .connect(f.executor)
      .executePayment(
        beforeBoundaryPaymentId,
        agentId,
        f.payTo.address,
        100n,
      );
    expect((await time.latest()) % 86400).to.equal(86399);
    expect(await f.vault.spentToday(agentId)).to.equal(100n);

    // This is the documented fixed-day reset, not a rolling 24-hour window.
    await time.increaseTo(nextDay);
    expect((await time.latest()) % 86400).to.equal(0);
    expect(await f.vault.spentToday(agentId)).to.equal(0n);

    const afterBoundaryPaymentId = ethers.id("boundary-after");
    await authorize(f, afterBoundaryPaymentId, 100n, {
      expiresAt: nextDay + 3600,
    });
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(
          afterBoundaryPaymentId,
          agentId,
          f.payTo.address,
          100n,
        ),
    ).to.emit(f.vault, "PaymentExecuted");
    expect(await f.vault.spentToday(agentId)).to.equal(100n);
  });

  it("lowered limit below spentToday blocks further payments", async () => {
    const f = await setup();
    await mintAndDeposit(f, 100n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    await authorize(f, ethers.id("spent"), 80n);
    await f.vault
      .connect(f.executor)
      .executePayment(ethers.id("spent"), agentId, f.payTo.address, 80n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 40n);
    await authorize(f, ethers.id("blocked"), 10n);
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(ethers.id("blocked"), agentId, f.payTo.address, 10n),
    ).to.be.revertedWithCustomError(f.vault, "DailyLimitExceeded");
  });

  it("fail closed: no authorization exists", async () => {
    const f = await setup();
    await mintAndDeposit(f, 100n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    const beforeRecipient = await f.asset.balanceOf(f.payTo.address);
    const beforeVault = await f.vault.balanceOf(agentId);
    const beforeSpent = await f.vault.spentToday(agentId);
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(ethers.id("missing"), agentId, f.payTo.address, 10n),
    ).to.be.revertedWith("PaymentManager: not authorized");
    expect(await f.vault.balanceOf(agentId)).to.equal(beforeVault);
    expect(await f.vault.spentToday(agentId)).to.equal(beforeSpent);
    expect(await f.asset.balanceOf(f.payTo.address)).to.equal(beforeRecipient);
  });

  it("fail closed: agent revoked after authorize", async () => {
    const f = await setup();
    await mintAndDeposit(f, 100n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    const pid = ethers.id("revoked");
    await authorize(f, pid, 10n);
    await f.registry.connect(f.registrar).setAgentStatus(agentId, 3);
    const beforeRecipient = await f.asset.balanceOf(f.payTo.address);
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(pid, agentId, f.payTo.address, 10n),
    ).to.be.revertedWith("PaymentManager: agent not active");
    expect(await f.vault.balanceOf(agentId)).to.equal(100n);
    expect(await f.vault.spentToday(agentId)).to.equal(0n);
    expect(await f.asset.balanceOf(f.payTo.address)).to.equal(beforeRecipient);
  });

  it("fail closed: provider suspended", async () => {
    const f = await setup();
    await mintAndDeposit(f, 100n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    const pid = ethers.id("provider-paused");
    await authorize(f, pid, 10n);
    await f.registry.connect(f.registrar).setProviderStatus(providerId, 2);
    const br = await f.asset.balanceOf(f.payTo.address);
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(pid, agentId, f.payTo.address, 10n),
    ).to.be.revertedWith("PaymentManager: provider not active");
    expect(await f.vault.balanceOf(agentId)).to.equal(100n);
    expect(await f.vault.spentToday(agentId)).to.equal(0n);
    expect(await f.asset.balanceOf(f.payTo.address)).to.equal(br);
  });

  it("fail closed: provider payTo changed", async () => {
    const f = await setup();
    await mintAndDeposit(f, 100n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    const pid = ethers.id("payto-changed");
    await authorize(f, pid, 10n);
    await f.registry
      .connect(f.registrar)
      .setProviderPayTo(providerId, f.stranger.address);
    const br = await f.asset.balanceOf(f.payTo.address);
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(pid, agentId, f.payTo.address, 10n),
    ).to.be.revertedWith("PaymentManager: payTo mismatch registry");
    expect(await f.vault.balanceOf(agentId)).to.equal(100n);
    expect(await f.vault.spentToday(agentId)).to.equal(0n);
    expect(await f.asset.balanceOf(f.payTo.address)).to.equal(br);
  });

  it("fail closed: new policy anchored", async () => {
    const f = await setup();
    await mintAndDeposit(f, 100n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    const pid = ethers.id("policy-new");
    await authorize(f, pid, 10n);
    await f.registry
      .connect(f.registrar)
      .anchorPolicy(agentId, ethers.id("policy-v2"), 2);
    const br = await f.asset.balanceOf(f.payTo.address);
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(pid, agentId, f.payTo.address, 10n),
    ).to.be.revertedWith("PaymentManager: policy hash mismatch registry");
    expect(await f.vault.balanceOf(agentId)).to.equal(100n);
    expect(await f.vault.spentToday(agentId)).to.equal(0n);
    expect(await f.asset.balanceOf(f.payTo.address)).to.equal(br);
  });

  it("fail closed: policy revoked after authorize", async () => {
    const f = await setup();
    await mintAndDeposit(f, 100n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    const pid = ethers.id("policy-revoked");
    await authorize(f, pid, 10n);
    await f.registry.connect(f.registrar).revokePolicy(agentId);
    const recipientBalance = await f.asset.balanceOf(f.payTo.address);

    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(pid, agentId, f.payTo.address, 10n),
    ).to.be.revertedWith("PaymentManager: policy revoked");
    expect(await f.vault.balanceOf(agentId)).to.equal(100n);
    expect(await f.vault.spentToday(agentId)).to.equal(0n);
    expect(await f.asset.balanceOf(f.payTo.address)).to.equal(recipientBalance);
  });

  it("fail closed: hard limit lowered", async () => {
    const f = await setup();
    await mintAndDeposit(f, 100n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    const pid = ethers.id("limit-low");
    await authorize(f, pid, 10n);
    await f.registry.connect(f.registrar).setAgentHardLimit(agentId, 9n);
    const br = await f.asset.balanceOf(f.payTo.address);
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(pid, agentId, f.payTo.address, 10n),
    ).to.be.revertedWith("PaymentManager: hard limit exceeded");
    expect(await f.vault.balanceOf(agentId)).to.equal(100n);
    expect(await f.vault.spentToday(agentId)).to.equal(0n);
    expect(await f.asset.balanceOf(f.payTo.address)).to.equal(br);
  });

  it("fail closed: authorization expired", async () => {
    const f = await setup();
    await mintAndDeposit(f, 100n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    const pid = ethers.id("expired");
    await authorize(f, pid, 10n, { expiresAt: (await time.latest()) + 10 });
    await time.increaseTo((await time.latest()) + 11);
    const br = await f.asset.balanceOf(f.payTo.address);
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(pid, agentId, f.payTo.address, 10n),
    ).to.be.revertedWith("PaymentManager: expired");
    expect(await f.vault.balanceOf(agentId)).to.equal(100n);
    expect(await f.vault.spentToday(agentId)).to.equal(0n);
    expect(await f.asset.balanceOf(f.payTo.address)).to.equal(br);
  });

  it("fail closed: authorization revoked", async () => {
    const f = await setup();
    await mintAndDeposit(f, 100n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    const pid = ethers.id("auth-revoked");
    await authorize(f, pid, 10n);
    await f.manager.connect(f.authorizer).revoke(pid);
    const br = await f.asset.balanceOf(f.payTo.address);
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(pid, agentId, f.payTo.address, 10n),
    ).to.be.revertedWith("PaymentManager: not authorized");
    expect(await f.vault.balanceOf(agentId)).to.equal(100n);
    expect(await f.vault.spentToday(agentId)).to.equal(0n);
    expect(await f.asset.balanceOf(f.payTo.address)).to.equal(br);
  });

  it("fail closed: paymentId replay after consumed", async () => {
    const f = await setup();
    await mintAndDeposit(f, 100n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    const pid = ethers.id("replay");
    await authorize(f, pid, 10n);
    await f.vault
      .connect(f.executor)
      .executePayment(pid, agentId, f.payTo.address, 10n);
    const beforeVault = await f.vault.balanceOf(agentId);
    const beforeSpent = await f.vault.spentToday(agentId);
    const br = await f.asset.balanceOf(f.payTo.address);
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(pid, agentId, f.payTo.address, 10n),
    ).to.be.revertedWith("PaymentManager: not authorized");
    expect(await f.vault.balanceOf(agentId)).to.equal(beforeVault);
    expect(await f.vault.spentToday(agentId)).to.equal(beforeSpent);
    expect(await f.asset.balanceOf(f.payTo.address)).to.equal(br);
  });

  it("fail closed: amount differs from authorization", async () => {
    const f = await setup();
    await mintAndDeposit(f, 100n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    const pid = ethers.id("amount-mismatch");
    await authorize(f, pid, 10n);
    const br = await f.asset.balanceOf(f.payTo.address);
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(pid, agentId, f.payTo.address, 11n),
    ).to.be.revertedWith("PaymentManager: amount mismatch");
    expect(await f.vault.balanceOf(agentId)).to.equal(100n);
    expect(await f.vault.spentToday(agentId)).to.equal(0n);
    expect(await f.asset.balanceOf(f.payTo.address)).to.equal(br);
  });

  it("fail closed: payTo differs from authorization", async () => {
    const f = await setup();
    await mintAndDeposit(f, 100n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    const pid = ethers.id("payto-mismatch");
    await authorize(f, pid, 10n);
    const br = await f.asset.balanceOf(f.payTo.address);
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(pid, agentId, f.stranger.address, 10n),
    ).to.be.revertedWith("PaymentManager: payTo mismatch");
    expect(await f.vault.balanceOf(agentId)).to.equal(100n);
    expect(await f.vault.spentToday(agentId)).to.equal(0n);
    expect(await f.asset.balanceOf(f.payTo.address)).to.equal(br);
  });

  it("withdraw is restricted to FUND_MANAGER", async () => {
    const f = await setup();
    await expect(
      f.vault.connect(f.stranger).withdraw(agentId, f.payTo.address, 1n),
    ).to.be.revertedWithCustomError(
      f.vault,
      "AccessControlUnauthorizedAccount",
    );
  });
  it("withdraw success updates balance and emits event", async () => {
    const f = await setup();
    await mintAndDeposit(f, 100n);
    await expect(
      f.vault.connect(f.fundManager).withdraw(agentId, f.payTo.address, 40n),
    )
      .to.emit(f.vault, "Withdrawn")
      .withArgs(agentId, f.payTo.address, 40n);
    expect(await f.vault.balanceOf(agentId)).to.equal(60n);
    expect(await f.asset.balanceOf(f.payTo.address)).to.equal(40n);
  });
  it("withdraw amount greater than balance reverts", async () => {
    const f = await setup();
    await mintAndDeposit(f, 10n);
    await expect(
      f.vault.connect(f.fundManager).withdraw(agentId, f.payTo.address, 11n),
    ).to.be.revertedWithCustomError(f.vault, "InsufficientBalance");
  });
  it("withdraw zero address reverts", async () => {
    const f = await setup();
    await mintAndDeposit(f, 10n);
    await expect(
      f.vault.connect(f.fundManager).withdraw(agentId, ethers.ZeroAddress, 1n),
    ).to.be.revertedWithCustomError(f.vault, "ZeroRecipient");
  });
  it("withdraw zero amount reverts", async () => {
    const f = await setup();
    await mintAndDeposit(f, 10n);
    await expect(
      f.vault.connect(f.fundManager).withdraw(agentId, f.payTo.address, 0n),
    ).to.be.revertedWithCustomError(f.vault, "ZeroAmount");
  });
  it("withdraw works while agent is Paused", async () => {
    const f = await setup();
    await mintAndDeposit(f, 10n);
    await f.registry.connect(f.registrar).setAgentStatus(agentId, 2);
    await expect(
      f.vault.connect(f.fundManager).withdraw(agentId, f.payTo.address, 10n),
    ).to.emit(f.vault, "Withdrawn");
  });
  it("withdraw works while agent is Revoked", async () => {
    const f = await setup();
    await mintAndDeposit(f, 10n);
    await f.registry.connect(f.registrar).setAgentStatus(agentId, 3);
    await expect(
      f.vault.connect(f.fundManager).withdraw(agentId, f.payTo.address, 10n),
    ).to.emit(f.vault, "Withdrawn");
  });
  it("withdraw works while vault is paused", async () => {
    const f = await setup();
    await mintAndDeposit(f, 10n);
    await f.vault.connect(f.pauser).pause();
    await expect(
      f.vault.connect(f.fundManager).withdraw(agentId, f.payTo.address, 10n),
    ).to.emit(f.vault, "Withdrawn");
  });

  it("pause is restricted to PAUSER_ROLE", async () => {
    const f = await setup();
    await expect(
      f.vault.connect(f.stranger).pause(),
    ).to.be.revertedWithCustomError(
      f.vault,
      "AccessControlUnauthorizedAccount",
    );
  });
  it("unpause is restricted to PAUSER_ROLE", async () => {
    const f = await setup();
    await f.vault.connect(f.pauser).pause();
    await expect(
      f.vault.connect(f.stranger).unpause(),
    ).to.be.revertedWithCustomError(
      f.vault,
      "AccessControlUnauthorizedAccount",
    );
  });
  it("pause and unpause succeed for PAUSER_ROLE", async () => {
    const f = await setup();
    await f.vault.connect(f.pauser).pause();
    expect(await f.vault.paused()).to.equal(true);
    await f.vault.connect(f.pauser).unpause();
    expect(await f.vault.paused()).to.equal(false);
  });

  it("views return correct values and unknown agent is zero", async () => {
    const f = await setup();
    expect(await f.vault.balanceOf(agentId)).to.equal(0n);
    expect(await f.vault.dailyLimitOf(agentId)).to.equal(0n);
    expect(await f.vault.spentToday(agentId)).to.equal(0n);
    expect(await f.vault.balanceOf(ethers.id("unknown-view"))).to.equal(0n);
    await mintAndDeposit(f, 50n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    expect(await f.vault.balanceOf(agentId)).to.equal(50n);
    expect(await f.vault.dailyLimitOf(agentId)).to.equal(100n);
  });

  it("accounting invariant across deposits, payments and withdrawals", async () => {
    const f = await setup();
    await f.registry
      .connect(f.registrar)
      .registerAgent(agentId2, 100_000n, metadataHash);
    await mintAndDeposit(f, 100n);
    await f.asset.mint(f.admin.address, 100n);
    await f.asset.connect(f.admin).approve(await f.vault.getAddress(), 100n);
    await f.vault.deposit(agentId2, 100n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    await authorize(f, ethers.id("inv"), 50n);
    await f.vault
      .connect(f.executor)
      .executePayment(ethers.id("inv"), agentId, f.payTo.address, 50n);
    await f.vault
      .connect(f.fundManager)
      .withdraw(agentId, f.payTo.address, 20n);
    const vaultToken = await f.asset.balanceOf(await f.vault.getAddress());
    const sum =
      (await f.vault.balanceOf(agentId)) + (await f.vault.balanceOf(agentId2));
    expect(vaultToken).to.equal(sum);
  });

  it("accounting invariant still holds after revoking one of two agents", async () => {
    const f = await setup();
    await f.registry
      .connect(f.registrar)
      .registerAgent(agentId2, 100_000n, metadataHash);
    await mintAndDeposit(f, 100n, f.admin, agentId);
    await mintAndDeposit(f, 150n, f.admin, agentId2);
    await f.vault.connect(f.pauser).revokeAgent(agentId);
    await f.vault
      .connect(f.fundManager)
      .withdraw(agentId, f.payTo.address, 25n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId2, 100n);

    const vaultToken = await f.asset.balanceOf(await f.vault.getAddress());
    const agentBalances =
      (await f.vault.balanceOf(agentId)) +
      (await f.vault.balanceOf(agentId2));
    expect(vaultToken).to.equal(agentBalances);
  });

  it("malicious deposit callback reverts and state is unchanged", async () => {
    const f = await setup("MaliciousERC20");
    await f.registry
      .connect(f.registrar)
      .registerAgent(agentId2, 100_000n, metadataHash);
    await f.vault.grantRole(
      await f.vault.EXECUTOR_ROLE(),
      await f.asset.getAddress(),
    );
    await f.vault.grantRole(
      await f.vault.FUND_MANAGER_ROLE(),
      await f.asset.getAddress(),
    );
    await f.asset.mint(f.admin.address, 100n);
    await f.asset.connect(f.admin).approve(await f.vault.getAddress(), 100n);
    await f.asset.setCallback(
      await f.vault.getAddress(),
      1,
      agentId,
      ethers.ZeroHash,
    );
    await expect(f.vault.deposit(agentId, 100n)).to.be.revertedWithCustomError(
      f.vault,
      "ReentrancyGuardReentrantCall",
    );
    expect(await f.vault.balanceOf(agentId)).to.equal(0n);
  });

  it("malicious withdraw callback reverts and state is unchanged", async () => {
    const f = await setup("MaliciousERC20");
    await mintAndDeposit(f, 100n);
    await f.vault.grantRole(
      await f.vault.FUND_MANAGER_ROLE(),
      await f.asset.getAddress(),
    );
    await f.asset.mint(await f.asset.getAddress(), 100n);
    await f.asset.setCallback(
      await f.vault.getAddress(),
      2,
      agentId,
      ethers.ZeroHash,
    );
    await expect(
      f.vault
        .connect(f.fundManager)
        .withdraw(agentId, await f.asset.getAddress(), 50n),
    ).to.be.revertedWithCustomError(f.vault, "ReentrancyGuardReentrantCall");
    expect(await f.vault.balanceOf(agentId)).to.equal(100n);
  });

  it("malicious execute callback reverts and state is unchanged", async () => {
    const f = await setup("MaliciousERC20");
    await mintAndDeposit(f, 100n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 100n);
    await f.vault.grantRole(
      await f.vault.EXECUTOR_ROLE(),
      await f.asset.getAddress(),
    );
    const pid = ethers.id("evil-exec");
    await authorize(f, pid, 50n);
    await f.asset.setCallback(await f.vault.getAddress(), 3, agentId, pid);
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(pid, agentId, f.payTo.address, 50n),
    ).to.be.revertedWithCustomError(f.vault, "ReentrancyGuardReentrantCall");
    expect(await f.vault.balanceOf(agentId)).to.equal(100n);
    expect(await f.vault.spentToday(agentId)).to.equal(0n);
  });

  it("smoke: funds, authorizes and executes a payment", async () => {
    const f = await setup();
    await mintAndDeposit(f, 1_000n);
    await f.vault.connect(f.fundManager).setDailyLimit(agentId, 1_000n);
    const pid = ethers.id("smoke-payment");
    await authorize(f, pid, 1_000n);
    await expect(
      f.vault
        .connect(f.executor)
        .executePayment(pid, agentId, f.payTo.address, 1_000n),
    ).to.emit(f.vault, "PaymentExecuted");
    expect(await f.asset.balanceOf(f.payTo.address)).to.equal(1_000n);
    expect(await f.vault.balanceOf(agentId)).to.equal(0n);
  });
});
