import { expect } from "chai";
import { ethers } from "hardhat";
import { time } from "@nomicfoundation/hardhat-network-helpers";
import { AegoraPaymentManager, AegoraRegistry, MockERC20 } from "../typechain-types";
import { HardhatEthersSigner } from "@nomicfoundation/hardhat-ethers/signers";

describe("AegoraPaymentManager", () => {
  const paymentId = ethers.id("payment-1");
  const agentId = ethers.id("agent-1");
  const providerId = ethers.id("provider-1");
  const policyHash = ethers.id("policy-v1");
  const policyVersion = 1n;
  const approvalRef = ethers.ZeroHash;
  const metadataHash = ethers.id("metadata");

  let manager: AegoraPaymentManager;
  let registry: AegoraRegistry;
  let settlementAsset: MockERC20;
  let admin: HardhatEthersSigner;
  let authorizer: HardhatEthersSigner;
  let settler: HardhatEthersSigner;
  let registrar: HardhatEthersSigner;
  let stranger: HardhatEthersSigner;
  let payTo: HardhatEthersSigner;

  const amount = 50_000n;
  const hardLimit = 50_000n;

  beforeEach(async () => {
    [admin, authorizer, settler, registrar, stranger, payTo] = await ethers.getSigners();

    const registryFactory = await ethers.getContractFactory("AegoraRegistry");
    registry = await registryFactory.deploy(admin.address);
    await registry.waitForDeployment();

    const assetFactory = await ethers.getContractFactory("MockERC20");
    settlementAsset = await assetFactory.deploy("Mock USDC", "mUSDC");
    await settlementAsset.waitForDeployment();

    const managerFactory = await ethers.getContractFactory("AegoraPaymentManager");
    manager = await managerFactory.deploy(
      admin.address,
      await registry.getAddress(),
      await settlementAsset.getAddress(),
    );
    await manager.waitForDeployment();

    await registry.grantRole(await registry.REGISTRAR_ROLE(), registrar.address);
    await registry.connect(registrar).registerAgent(agentId, hardLimit, metadataHash);
    await registry.connect(registrar).registerProvider(providerId, payTo.address, metadataHash);
    await registry.connect(registrar).anchorPolicy(agentId, policyHash, 1);

    await manager.grantRole(await manager.AUTHORIZER_ROLE(), authorizer.address);
    await manager.grantRole(await manager.SETTLER_ROLE(), settler.address);
  });

  async function authorize(overrides: Partial<{
    paymentId: string;
    agentId: string;
    providerId: string;
    amount: bigint;
    expiresAt: number;
    payTo: string;
    asset: string;
    policyHash: string;
    policyVersion: number;
  }> = {}) {
    const expiresAt = overrides.expiresAt ?? (await time.latest()) + 3600;
    return manager.connect(authorizer).authorize(
      overrides.paymentId ?? paymentId,
      overrides.agentId ?? agentId,
      overrides.providerId ?? providerId,
      overrides.payTo ?? payTo.address,
      overrides.asset ?? await settlementAsset.getAddress(),
      overrides.amount ?? amount,
      overrides.policyHash ?? policyHash,
      overrides.policyVersion ?? Number(policyVersion),
      approvalRef,
      expiresAt,
    );
  }

  async function isReady() {
    return manager.isReadyForSettlement(
      paymentId,
      agentId,
      payTo.address,
      await settlementAsset.getAddress(),
      amount,
    );
  }

  async function consume() {
    return manager.connect(settler).consume(
      paymentId,
      agentId,
      payTo.address,
      await settlementAsset.getAddress(),
      amount,
    );
  }

  it("authorize succeeds when everything is valid", async () => {
    const expiresAt = (await time.latest()) + 3600;
    await expect(authorize({ expiresAt }))
      .to.emit(manager, "AuthorizationRecorded")
      .withArgs(
        paymentId,
        agentId,
        payTo.address,
        await settlementAsset.getAddress(),
        amount,
        policyHash,
        policyVersion,
        approvalRef,
        expiresAt,
        providerId,
        (await ethers.provider.getNetwork()).chainId,
      );
    const auth = await manager.getAuthorization(paymentId);
    expect(auth.status).to.equal(1);
    expect(auth.agentId).to.equal(agentId);
    expect(auth.providerId).to.equal(providerId);
    expect(auth.amountBaseUnits).to.equal(amount);
    expect(auth.payTo).to.equal(payTo.address);
  });

  it("records a bound authorization", async () => {
    const expiresAt = (await time.latest()) + 3600;
    await expect(authorize({ expiresAt }))
      .to.emit(manager, "AuthorizationRecorded")
      .withArgs(
        paymentId,
        agentId,
        payTo.address,
        await settlementAsset.getAddress(),
        amount,
        policyHash,
        policyVersion,
        approvalRef,
        expiresAt,
        providerId,
        (await ethers.provider.getNetwork()).chainId,
      );
    const auth = await manager.getAuthorization(paymentId);
    expect(auth.status).to.equal(1);
    expect(auth.amountBaseUnits).to.equal(amount);
    expect(auth.payTo).to.equal(payTo.address);
  });

  it("rejects unauthorized authorize caller", async () => {
    await expect(manager.connect(stranger).authorize(
      paymentId, agentId, providerId, payTo.address,
      await settlementAsset.getAddress(), amount, policyHash, 1,
      approvalRef, (await time.latest()) + 3600,
    )).to.be.revertedWithCustomError(manager, "AccessControlUnauthorizedAccount");
  });

  it("rejects zero addresses and zero amount", async () => {
    const expiresAt = (await time.latest()) + 3600;
    await expect(manager.connect(authorizer).authorize(
      paymentId, agentId, providerId, ethers.ZeroAddress,
      await settlementAsset.getAddress(), amount, policyHash, 1,
      approvalRef, expiresAt,
    )).to.be.revertedWith("PaymentManager: zero payTo");

    await expect(manager.connect(authorizer).authorize(
      paymentId, agentId, providerId, payTo.address,
      await settlementAsset.getAddress(), 0, policyHash, 1,
      approvalRef, expiresAt,
    )).to.be.revertedWith("PaymentManager: zero amount");
  });

  it("prevents paymentId replay on authorize", async () => {
    await authorize();
    await expect(authorize()).to.be.revertedWith("PaymentManager: paymentId used");
  });

  it("rejects amount/recipient mismatch on consume", async () => {
    await authorize();
    await expect(manager.connect(settler).consume(
      paymentId, agentId, payTo.address, await settlementAsset.getAddress(), amount + 1n,
    )).to.be.revertedWith("PaymentManager: amount mismatch");

    await expect(manager.connect(settler).consume(
      paymentId, agentId, stranger.address, await settlementAsset.getAddress(), amount,
    )).to.be.revertedWith("PaymentManager: payTo mismatch");
  });

  it("rejects unauthorized settler", async () => {
    await authorize();
    await expect(manager.connect(stranger).consume(
      paymentId, agentId, payTo.address, await settlementAsset.getAddress(), amount,
    )).to.be.revertedWithCustomError(manager, "AccessControlUnauthorizedAccount");
  });

  it("consumes once and blocks replay", async () => {
    await authorize();
    expect(await isReady()).to.equal(true);
    await expect(consume()).to.emit(manager, "AuthorizationConsumed");
    await expect(consume()).to.be.revertedWith("PaymentManager: not authorized");
  });

  it("one-time consumption still holds", async () => {
    await authorize();
    await consume();
    await expect(consume()).to.be.revertedWith("PaymentManager: not authorized");
  });

  it("expiry is allowed at exactly expiresAt", async () => {
    const expiresAt = (await time.latest()) + 10;
    await authorize({ expiresAt });
    await time.setNextBlockTimestamp(expiresAt);
    await expect(consume()).to.emit(manager, "AuthorizationConsumed");
  });

  it("expiry reverts at expiresAt + 1", async () => {
    const expiresAt = (await time.latest()) + 10;
    await authorize({ expiresAt });
    await time.increaseTo(expiresAt + 1);
    await expect(consume()).to.be.revertedWith("PaymentManager: expired");
  });

  it("rejects consume when paused", async () => {
    await authorize();
    await manager.connect(admin).pause();
    await expect(consume()).to.be.revertedWithCustomError(manager, "EnforcedPause");
  });

  it("allows revoke before consume", async () => {
    await authorize();
    await expect(manager.connect(authorizer).revoke(paymentId)).to.emit(manager, "AuthorizationRevoked");
    await expect(consume()).to.be.revertedWith("PaymentManager: not authorized");
  });

  it("reverts for paused agent at authorize", async () => {
    await registry.connect(registrar).setAgentStatus(agentId, 2);
    await expect(authorize()).to.be.revertedWith("PaymentManager: agent not active");
  });

  it("reverts for revoked agent at authorize", async () => {
    await registry.connect(registrar).setAgentStatus(agentId, 3);
    await expect(authorize()).to.be.revertedWith("PaymentManager: agent not active");
  });

  it("reverts for unregistered agent at authorize", async () => {
    await expect(authorize({ agentId: ethers.id("unknown-agent") }))
      .to.be.revertedWith("PaymentManager: agent not active");
  });

  it("reverts for paused provider at authorize", async () => {
    await registry.connect(registrar).setProviderStatus(providerId, 2);
    await expect(authorize()).to.be.revertedWith("PaymentManager: provider not active");
  });

  it("reverts for revoked provider at authorize", async () => {
    await registry.connect(registrar).setProviderStatus(providerId, 3);
    await expect(authorize()).to.be.revertedWith("PaymentManager: provider not active");
  });

  it("reverts for unregistered provider at authorize", async () => {
    await expect(authorize({ providerId: ethers.id("unknown-provider") }))
      .to.be.revertedWith("PaymentManager: provider not active");
  });

  it("reverts when payTo differs from the Registry payTo", async () => {
    await expect(authorize({ payTo: stranger.address }))
      .to.be.revertedWith("PaymentManager: payTo mismatch registry");
  });

  it("reverts when asset != settlementAsset", async () => {
    const wrongAsset = await (await ethers.getContractFactory("MockERC20")).deploy("Wrong Asset", "WRONG");
    await wrongAsset.waitForDeployment();
    await expect(authorize({ asset: await wrongAsset.getAddress() }))
      .to.be.revertedWith("PaymentManager: wrong settlement asset");
  });

  it("amount == hard limit succeeds", async () => {
    const expiresAt = (await time.latest()) + 3600;
    await expect(authorize({ amount: hardLimit, expiresAt }))
      .to.emit(manager, "AuthorizationRecorded")
      .withArgs(
        paymentId,
        agentId,
        payTo.address,
        await settlementAsset.getAddress(),
        hardLimit,
        policyHash,
        policyVersion,
        approvalRef,
        expiresAt,
        providerId,
        (await ethers.provider.getNetwork()).chainId,
      );
  });

  it("hard limit + 1 reverts", async () => {
    await expect(authorize({ amount: hardLimit + 1n }))
      .to.be.revertedWith("PaymentManager: hard limit exceeded");
  });

  it("constructor rejects zero addresses", async () => {
    const factory = await ethers.getContractFactory("AegoraPaymentManager");
    await expect(factory.deploy(ethers.ZeroAddress, await registry.getAddress(), await settlementAsset.getAddress()))
      .to.be.revertedWith("PaymentManager: zero admin");
    await expect(factory.deploy(admin.address, ethers.ZeroAddress, await settlementAsset.getAddress()))
      .to.be.revertedWith("PaymentManager: zero registry");
    await expect(factory.deploy(admin.address, await registry.getAddress(), ethers.ZeroAddress))
      .to.be.revertedWith("PaymentManager: zero settlement asset");
  });

  it("authorize with a never-anchored policy reverts", async () => {
    const unknownAgent = ethers.id("unknown-policy-agent");
    await registry.connect(registrar).registerAgent(unknownAgent, hardLimit, metadataHash);
    await expect(authorize({ agentId: unknownAgent }))
      .to.be.revertedWith("PaymentManager: policy not anchored");
  });

  it("authorize with the anchored policy succeeds", async () => {
    const expiresAt = (await time.latest()) + 3600;
    await expect(authorize({ expiresAt }))
      .to.emit(manager, "AuthorizationRecorded")
      .withArgs(
        paymentId,
        agentId,
        payTo.address,
        await settlementAsset.getAddress(),
        amount,
        policyHash,
        policyVersion,
        approvalRef,
        expiresAt,
        providerId,
        (await ethers.provider.getNetwork()).chainId,
      );
  });

  it("authorize reverts for a revoked policy", async () => {
    await registry.connect(registrar).revokePolicy(agentId);
    await expect(authorize()).to.be.revertedWith("PaymentManager: policy revoked");
  });

  it("authorize reverts for an expired policy", async () => {
    const expiresAt = (await time.latest()) + 10;
    await registry.connect(registrar).setPolicyExpiry(agentId, expiresAt);
    await time.increaseTo(expiresAt + 1);
    await expect(authorize()).to.be.revertedWith("PaymentManager: policy expired");
  });

  it("a policy revoked after authorize blocks consume and readiness", async () => {
    await authorize();
    await registry.connect(registrar).revokePolicy(agentId);

    await expect(consume()).to.be.revertedWith("PaymentManager: policy revoked");
    expect(await isReady()).to.equal(false);
  });

  it("a policy expiring after authorize blocks consume and readiness", async () => {
    await authorize();
    const expiresAt = (await time.latest()) + 10;
    await registry.connect(registrar).setPolicyExpiry(agentId, expiresAt);
    await time.increaseTo(expiresAt + 1);

    await expect(consume()).to.be.revertedWith("PaymentManager: policy expired");
    expect(await isReady()).to.equal(false);
  });

  it("agent revoked in the Registry after authorize, then consume reverts", async () => {
    await authorize();
    await registry.connect(registrar).setAgentStatus(agentId, 3);
    await expect(consume()).to.be.revertedWith("PaymentManager: agent not active");
  });

  it("agent paused after authorize, then consume reverts", async () => {
    await authorize();
    await registry.connect(registrar).setAgentStatus(agentId, 2);
    await expect(consume()).to.be.revertedWith("PaymentManager: agent not active");
  });

  it("provider suspended after authorize, then consume reverts", async () => {
    await authorize();
    await registry.connect(registrar).setProviderStatus(providerId, 2);
    await expect(consume()).to.be.revertedWith("PaymentManager: provider not active");
  });

  it("provider payTo changed after authorize, then consume reverts", async () => {
    await authorize();
    await registry.connect(registrar).setProviderPayTo(providerId, stranger.address);
    await expect(consume()).to.be.revertedWith("PaymentManager: payTo mismatch registry");
  });

  it("new policy anchored after authorize, then consume reverts", async () => {
    await authorize();
    await registry.connect(registrar).anchorPolicy(agentId, ethers.id("policy-v2"), 2);
    await expect(consume()).to.be.revertedWith("PaymentManager: policy hash mismatch registry");
  });

  it("hard limit lowered below the authorized amount after authorize, then consume reverts", async () => {
    await authorize();
    await registry.connect(registrar).setAgentHardLimit(agentId, amount - 1n);
    await expect(consume()).to.be.revertedWith("PaymentManager: hard limit exceeded");
  });

  it("stored chainId equals block.chainid and consume works on the same chain", async () => {
    await authorize();
    const auth = await manager.getAuthorization(paymentId);
    expect(auth.chainId).to.equal(BigInt(await ethers.provider.send("eth_chainId", [])));
    await expect(consume()).to.emit(manager, "AuthorizationConsumed");
  });

  it("isReadyForSettlement returns true when valid", async () => {
    await authorize();
    expect(await isReady()).to.equal(true);
  });

  it("isReadyForSettlement returns false for revoked agent", async () => {
    await authorize();
    await registry.connect(registrar).setAgentStatus(agentId, 3);
    expect(await isReady()).to.equal(false);
  });

  it("isReadyForSettlement returns false for paused agent", async () => {
    await authorize();
    await registry.connect(registrar).setAgentStatus(agentId, 2);
    expect(await isReady()).to.equal(false);
  });

  it("isReadyForSettlement returns false for suspended provider", async () => {
    await authorize();
    await registry.connect(registrar).setProviderStatus(providerId, 2);
    expect(await isReady()).to.equal(false);
  });

  it("isReadyForSettlement returns false for changed provider payTo", async () => {
    await authorize();
    await registry.connect(registrar).setProviderPayTo(providerId, stranger.address);
    expect(await isReady()).to.equal(false);
  });

  it("isReadyForSettlement returns false for changed policy", async () => {
    await authorize();
    await registry.connect(registrar).anchorPolicy(agentId, ethers.id("policy-v2"), 2);
    expect(await isReady()).to.equal(false);
  });

  it("isReadyForSettlement returns false for lowered hard limit", async () => {
    await authorize();
    await registry.connect(registrar).setAgentHardLimit(agentId, amount - 1n);
    expect(await isReady()).to.equal(false);
  });

  it("consume with mismatched asset reverts", async () => {
    await authorize();
    const wrongAsset = await (await ethers.getContractFactory("MockERC20")).deploy("Wrong Asset", "WRONG");
    await wrongAsset.waitForDeployment();
    await expect(manager.connect(settler).consume(
      paymentId, agentId, payTo.address, await wrongAsset.getAddress(), amount,
    )).to.be.revertedWith("PaymentManager: asset mismatch");
  });

  it("consume with mismatched agentId reverts", async () => {
    await authorize();
    await expect(manager.connect(settler).consume(
      paymentId, ethers.id("unknown-agent"), payTo.address,
      await settlementAsset.getAddress(), amount,
    )).to.be.revertedWith("PaymentManager: agent mismatch");
  });

  it("PaymentManager revoke is unauthorized without authorizer role", async () => {
    await authorize();
    await expect(manager.connect(stranger).revoke(paymentId))
      .to.be.revertedWithCustomError(manager, "AccessControlUnauthorizedAccount");
  });

  it("PaymentManager pause is unauthorized without pauser role", async () => {
    await expect(manager.connect(stranger).pause())
      .to.be.revertedWithCustomError(manager, "AccessControlUnauthorizedAccount");
  });

  it("PaymentManager unpause is unauthorized without pauser role", async () => {
    await manager.connect(admin).pause();
    await expect(manager.connect(stranger).unpause())
      .to.be.revertedWithCustomError(manager, "AccessControlUnauthorizedAccount");
  });
});
