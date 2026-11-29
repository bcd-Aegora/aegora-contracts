import { expect } from "chai";
import { ethers } from "hardhat";
import { time } from "@nomicfoundation/hardhat-network-helpers";
import { AegoraRegistry } from "../typechain-types";
import { HardhatEthersSigner } from "@nomicfoundation/hardhat-ethers/signers";

describe("AegoraRegistry", () => {
  const agentId = ethers.id("agent-1");
  const providerId = ethers.id("provider-1");
  const policyHash = ethers.id("policy-v1");
  const metadataHash = ethers.id("meta");

  let registry: AegoraRegistry;
  let admin: HardhatEthersSigner;
  let registrar: HardhatEthersSigner;
  let stranger: HardhatEthersSigner;
  let payTo: HardhatEthersSigner;

  beforeEach(async () => {
    [admin, registrar, stranger, payTo] = await ethers.getSigners();
    const factory = await ethers.getContractFactory("AegoraRegistry");
    registry = await factory.deploy(admin.address);
    await registry.waitForDeployment();
    await registry.grantRole(await registry.REGISTRAR_ROLE(), registrar.address);
  });

  it("registers an active agent with hard limit", async () => {
    await expect(registry.connect(registrar).registerAgent(agentId, 1_000_000n, metadataHash))
      .to.emit(registry, "AgentRegistered")
      .withArgs(agentId, 1_000_000n, metadataHash);

    const agent = await registry.getAgent(agentId);
    expect(agent.status).to.equal(1); // Active
    expect(await registry.isAgentSpendable(agentId)).to.equal(true);
  });

  it("rejects unauthorized registrar", async () => {
    await expect(
      registry.connect(stranger).registerAgent(agentId, 1n, metadataHash),
    ).to.be.revertedWithCustomError(registry, "AccessControlUnauthorizedAccount");
  });

  it("pauses and revokes agents", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await registry.connect(registrar).setAgentStatus(agentId, 2); // Paused
    expect(await registry.isAgentSpendable(agentId)).to.equal(false);

    await registry.connect(registrar).setAgentStatus(agentId, 3); // Revoked
    await expect(
      registry.connect(registrar).setAgentStatus(agentId, 1),
    ).to.be.revertedWith("Registry: revoked");
  });

  it("registers provider payTo and anchors policy", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await registry.connect(registrar).registerProvider(providerId, payTo.address, metadataHash);
    const provider = await registry.getProvider(providerId);
    expect(provider.payTo).to.equal(payTo.address);

    await registry.connect(registrar).anchorPolicy(agentId, policyHash, 1);
    const policy = await registry.getPolicy(agentId);
    expect(policy.policyHash).to.equal(policyHash);
    expect(policy.version).to.equal(1);
  });

  it("rejects zero payTo and duplicate evidence", async () => {
    await expect(
      registry.connect(registrar).registerProvider(providerId, ethers.ZeroAddress, metadataHash),
    ).to.be.revertedWith("Registry: zero payTo");

    const evidence = ethers.id("receipt-1");
    await registry.connect(registrar).anchorEvidence(evidence);
    await expect(
      registry.connect(registrar).anchorEvidence(evidence),
    ).to.be.revertedWith("Registry: evidence exists");
  });

  it("blocks writes while paused", async () => {
    await registry.connect(admin).pause();
    await expect(
      registry.connect(registrar).registerAgent(agentId, 1n, metadataHash),
    ).to.be.revertedWithCustomError(registry, "EnforcedPause");
  });

  it("pause is unauthorized without pauser role", async () => {
    await expect(registry.connect(stranger).pause())
      .to.be.revertedWithCustomError(registry, "AccessControlUnauthorizedAccount");
  });

  it("unpause is unauthorized without pauser role", async () => {
    await registry.connect(admin).pause();
    await expect(registry.connect(stranger).unpause())
      .to.be.revertedWithCustomError(registry, "AccessControlUnauthorizedAccount");
  });

  it("setAgentStatus is unauthorized without registrar role", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await expect(registry.connect(stranger).setAgentStatus(agentId, 2))
      .to.be.revertedWithCustomError(registry, "AccessControlUnauthorizedAccount");
  });

  it("setAgentHardLimit is unauthorized without registrar role", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await expect(registry.connect(stranger).setAgentHardLimit(agentId, 50n))
      .to.be.revertedWithCustomError(registry, "AccessControlUnauthorizedAccount");
  });

  it("registerProvider is unauthorized without registrar role", async () => {
    await expect(registry.connect(stranger).registerProvider(providerId, payTo.address, metadataHash))
      .to.be.revertedWithCustomError(registry, "AccessControlUnauthorizedAccount");
  });

  it("setProviderStatus is unauthorized without registrar role", async () => {
    await registry.connect(registrar).registerProvider(providerId, payTo.address, metadataHash);
    await expect(registry.connect(stranger).setProviderStatus(providerId, 2))
      .to.be.revertedWithCustomError(registry, "AccessControlUnauthorizedAccount");
  });

  it("setProviderPayTo is unauthorized without registrar role", async () => {
    await registry.connect(registrar).registerProvider(providerId, payTo.address, metadataHash);
    await expect(registry.connect(stranger).setProviderPayTo(providerId, stranger.address))
      .to.be.revertedWithCustomError(registry, "AccessControlUnauthorizedAccount");
  });

  it("anchorPolicy is unauthorized without registrar role", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await expect(registry.connect(stranger).anchorPolicy(agentId, policyHash, 1))
      .to.be.revertedWithCustomError(registry, "AccessControlUnauthorizedAccount");
  });

  it("anchorEvidence is unauthorized without registrar role", async () => {
    await expect(registry.connect(stranger).anchorEvidence(ethers.id("receipt-unauthorized")))
      .to.be.revertedWithCustomError(registry, "AccessControlUnauthorizedAccount");
  });

  it("anchorReceipt is restricted to REGISTRAR_ROLE", async () => {
    await expect(
      registry.connect(stranger).anchorReceipt(ethers.id("receipt-key"), ethers.id("receipt-hash")),
    ).to.be.revertedWithCustomError(registry, "AccessControlUnauthorizedAccount");
  });

  it("anchorReceipt reverts when the Registry is paused", async () => {
    await registry.connect(admin).pause();
    await expect(
      registry.connect(registrar).anchorReceipt(ethers.id("receipt-key"), ethers.id("receipt-hash")),
    ).to.be.revertedWithCustomError(registry, "EnforcedPause");
  });

  it("anchorReceipt rejects a zero receipt key", async () => {
    await expect(
      registry.connect(registrar).anchorReceipt(ethers.ZeroHash, ethers.id("receipt-hash")),
    ).to.be.revertedWith("Registry: zero receipt key");
  });

  it("anchorReceipt rejects a zero receipt hash", async () => {
    await expect(
      registry.connect(registrar).anchorReceipt(ethers.id("receipt-key"), ethers.ZeroHash),
    ).to.be.revertedWith("Registry: zero evidence");
  });

  it("anchorReceipt rejects a receipt key that already exists", async () => {
    const receiptKey = ethers.id("receipt-key");
    await registry.connect(registrar).anchorReceipt(receiptKey, ethers.id("receipt-hash-1"));
    await expect(
      registry.connect(registrar).anchorReceipt(receiptKey, ethers.id("receipt-hash-2")),
    ).to.be.revertedWith("Registry: receipt key exists");
  });

  it("anchorReceipt rejects a hash already anchored through anchorEvidence", async () => {
    const receiptHash = ethers.id("receipt-hash");
    await registry.connect(registrar).anchorEvidence(receiptHash);
    await expect(
      registry.connect(registrar).anchorReceipt(ethers.id("receipt-key"), receiptHash),
    ).to.be.revertedWith("Registry: evidence exists");
  });

  it("anchorEvidence rejects a hash already anchored through anchorReceipt", async () => {
    const receiptHash = ethers.id("receipt-hash");
    await registry.connect(registrar).anchorReceipt(ethers.id("receipt-key"), receiptHash);
    await expect(
      registry.connect(registrar).anchorEvidence(receiptHash),
    ).to.be.revertedWith("Registry: evidence exists");
  });

  it("getReceipt returns the anchored hash, timestamp and registrar", async () => {
    const receiptKey = ethers.id("payment-id");
    const receiptHash = ethers.id("receipt-hash");
    const tx = await registry.connect(registrar).anchorReceipt(receiptKey, receiptHash);
    const transactionReceipt = await tx.wait();
    const block = await ethers.provider.getBlock(transactionReceipt!.blockNumber);

    const receipt = await registry.getReceipt(receiptKey);
    expect(receipt.receiptHash).to.equal(receiptHash);
    expect(receipt.anchoredAt).to.equal(block!.timestamp);
    expect(receipt.anchoredBy).to.equal(registrar.address);
  });

  it("receiptExists returns true for an anchored key and false for a missing key", async () => {
    const receiptKey = ethers.id("payment-id");
    expect(await registry.receiptExists(receiptKey)).to.equal(false);
    await registry.connect(registrar).anchorReceipt(receiptKey, ethers.id("receipt-hash"));
    expect(await registry.receiptExists(receiptKey)).to.equal(true);
  });

  it("getReceipt returns a zeroed struct for a missing key", async () => {
    const receipt = await registry.getReceipt(ethers.id("missing-payment-id"));
    expect(receipt.receiptHash).to.equal(ethers.ZeroHash);
    expect(receipt.anchoredAt).to.equal(0);
    expect(receipt.anchoredBy).to.equal(ethers.ZeroAddress);
  });

  it("anchorReceipt marks its hash as existing evidence", async () => {
    const receiptHash = ethers.id("receipt-hash");
    await registry.connect(registrar).anchorReceipt(ethers.id("payment-id"), receiptHash);
    expect(await registry.hasEvidence(receiptHash)).to.equal(true);
  });

  it("anchorReceipt emits the exact receipt key, hash, timestamp and registrar", async () => {
    const receiptKey = ethers.id("payment-id");
    const receiptHash = ethers.id("receipt-hash");
    const tx = await registry.connect(registrar).anchorReceipt(receiptKey, receiptHash);
    const transactionReceipt = await tx.wait();
    const block = await ethers.provider.getBlock(transactionReceipt!.blockNumber);

    await expect(tx)
      .to.emit(registry, "ReceiptAnchored")
      .withArgs(receiptKey, receiptHash, block!.timestamp, registrar.address);
  });

  it("anchorReceipt accepts a different key with a different hash", async () => {
    const firstKey = ethers.id("payment-id-1");
    const secondKey = ethers.id("payment-id-2");
    const firstHash = ethers.id("receipt-hash-1");
    const secondHash = ethers.id("receipt-hash-2");
    await registry.connect(registrar).anchorReceipt(firstKey, firstHash);
    const tx = await registry.connect(registrar).anchorReceipt(secondKey, secondHash);
    const transactionReceipt = await tx.wait();
    const block = await ethers.provider.getBlock(transactionReceipt!.blockNumber);
    await expect(tx)
      .to.emit(registry, "ReceiptAnchored")
      .withArgs(secondKey, secondHash, block!.timestamp, registrar.address);

    expect((await registry.getReceipt(secondKey)).receiptHash).to.equal(secondHash);
  });

  it("first policy anchor succeeds", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await expect(registry.connect(registrar).anchorPolicy(agentId, policyHash, 1))
      .to.emit(registry, "PolicyAnchored")
      .withArgs(agentId, policyHash, 1);
  });

  it("anchorPolicy is allowed for a paused agent", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await registry.connect(registrar).setAgentStatus(agentId, 2);
    await expect(registry.connect(registrar).anchorPolicy(agentId, policyHash, 1))
      .to.emit(registry, "PolicyAnchored")
      .withArgs(agentId, policyHash, 1);
  });

  it("anchorPolicy reverts for a revoked agent", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await registry.connect(registrar).setAgentStatus(agentId, 3);
    await expect(
      registry.connect(registrar).anchorPolicy(agentId, policyHash, 1),
    ).to.be.revertedWith("Registry: revoked");
  });

  it("anchoring a higher policy version succeeds and updates getPolicy", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await registry.connect(registrar).anchorPolicy(agentId, policyHash, 1);
    const higherHash = ethers.id("policy-v2");
    await expect(registry.connect(registrar).anchorPolicy(agentId, higherHash, 2))
      .to.emit(registry, "PolicyAnchored")
      .withArgs(agentId, higherHash, 2);

    const policy = await registry.getPolicy(agentId);
    expect(policy.exists).to.equal(true);
    expect(policy.policyHash).to.equal(higherHash);
    expect(policy.version).to.equal(2);
  });

  it("anchoring the same policy version with a different hash reverts", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await registry.connect(registrar).anchorPolicy(agentId, policyHash, 1);
    await expect(
      registry.connect(registrar).anchorPolicy(agentId, ethers.id("different-v1"), 1),
    ).to.be.revertedWith("Registry: version not increasing");
  });

  it("anchoring the same policy version with the same hash reverts", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await registry.connect(registrar).anchorPolicy(agentId, policyHash, 1);
    await expect(
      registry.connect(registrar).anchorPolicy(agentId, policyHash, 1),
    ).to.be.revertedWith("Registry: version not increasing");
  });

  it("anchoring a lower policy version reverts and the stored policy is unchanged", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await registry.connect(registrar).anchorPolicy(agentId, policyHash, 2);
    await expect(
      registry.connect(registrar).anchorPolicy(agentId, ethers.id("policy-v1"), 1),
    ).to.be.revertedWith("Registry: version not increasing");

    const policy = await registry.getPolicy(agentId);
    expect(policy.exists).to.equal(true);
    expect(policy.policyHash).to.equal(policyHash);
    expect(policy.version).to.equal(2);
  });

  it("revokePolicy is restricted to REGISTRAR_ROLE", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await registry.connect(registrar).anchorPolicy(agentId, policyHash, 1);
    await expect(registry.connect(stranger).revokePolicy(agentId))
      .to.be.revertedWithCustomError(registry, "AccessControlUnauthorizedAccount");
  });

  it("revokePolicy reverts when no policy exists", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await expect(registry.connect(registrar).revokePolicy(agentId))
      .to.be.revertedWith("Registry: policy not found");
  });

  it("revokePolicy reverts when the policy is already revoked", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await registry.connect(registrar).anchorPolicy(agentId, policyHash, 1);
    await registry.connect(registrar).revokePolicy(agentId);
    await expect(registry.connect(registrar).revokePolicy(agentId))
      .to.be.revertedWith("Registry: policy revoked");
  });

  it("revokePolicy emits its event and makes the policy inactive", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await registry.connect(registrar).anchorPolicy(agentId, policyHash, 1);
    await expect(registry.connect(registrar).revokePolicy(agentId))
      .to.emit(registry, "PolicyRevoked")
      .withArgs(agentId, policyHash, 1);

    const policy = await registry.getPolicy(agentId);
    expect(policy.revoked).to.equal(true);
    expect(await registry.isPolicyActive(agentId)).to.equal(false);
    await expect(registry.getActivePolicy(agentId))
      .to.be.revertedWith("Registry: no active policy");
  });

  it("a revoked policy cannot be re-anchored at the same version but a higher version can", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await registry.connect(registrar).anchorPolicy(agentId, policyHash, 1);
    await registry.connect(registrar).revokePolicy(agentId);
    await expect(registry.connect(registrar).anchorPolicy(agentId, policyHash, 1))
      .to.be.revertedWith("Registry: version not increasing");

    const higherHash = ethers.id("policy-v2");
    await registry.connect(registrar).anchorPolicy(agentId, higherHash, 2);
    const policy = await registry.getPolicy(agentId);
    expect(policy.policyHash).to.equal(higherHash);
    expect(policy.version).to.equal(2);
    expect(policy.revoked).to.equal(false);
    expect(policy.expiresAt).to.equal(0);
    expect(await registry.isPolicyActive(agentId)).to.equal(true);
  });

  it("setPolicyExpiry is restricted to REGISTRAR_ROLE", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await registry.connect(registrar).anchorPolicy(agentId, policyHash, 1);
    await expect(registry.connect(stranger).setPolicyExpiry(agentId, 0))
      .to.be.revertedWithCustomError(registry, "AccessControlUnauthorizedAccount");
  });

  it("setPolicyExpiry reverts when no policy exists", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await expect(registry.connect(registrar).setPolicyExpiry(agentId, 0))
      .to.be.revertedWith("Registry: policy not found");
  });

  it("setPolicyExpiry reverts when the policy is revoked", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await registry.connect(registrar).anchorPolicy(agentId, policyHash, 1);
    await registry.connect(registrar).revokePolicy(agentId);
    await expect(registry.connect(registrar).setPolicyExpiry(agentId, 0))
      .to.be.revertedWith("Registry: policy revoked");
  });

  it("setPolicyExpiry reverts when expiresAt is in the past", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await registry.connect(registrar).anchorPolicy(agentId, policyHash, 1);
    const past = (await ethers.provider.getBlock("latest"))!.timestamp - 1;
    await expect(registry.connect(registrar).setPolicyExpiry(agentId, past))
      .to.be.revertedWith("Registry: policy expiry in past");
  });

  it("setPolicyExpiry emits an event and zero clears the expiry", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await registry.connect(registrar).anchorPolicy(agentId, policyHash, 1);
    const expiresAt = (await ethers.provider.getBlock("latest"))!.timestamp + 100;
    await expect(registry.connect(registrar).setPolicyExpiry(agentId, expiresAt))
      .to.emit(registry, "PolicyExpirySet")
      .withArgs(agentId, 1, expiresAt);
    expect((await registry.getPolicy(agentId)).expiresAt).to.equal(expiresAt);

    await expect(registry.connect(registrar).setPolicyExpiry(agentId, 0))
      .to.emit(registry, "PolicyExpirySet")
      .withArgs(agentId, 1, 0);
    expect((await registry.getPolicy(agentId)).expiresAt).to.equal(0);
    expect(await registry.isPolicyActive(agentId)).to.equal(true);
  });

  it("a new policy anchor resets expiry and revocation state", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await registry.connect(registrar).anchorPolicy(agentId, policyHash, 1);
    const expiresAt = (await ethers.provider.getBlock("latest"))!.timestamp + 100;
    await registry.connect(registrar).setPolicyExpiry(agentId, expiresAt);
    await registry.connect(registrar).revokePolicy(agentId);
    await registry.connect(registrar).anchorPolicy(agentId, ethers.id("policy-v2"), 2);

    const policy = await registry.getPolicy(agentId);
    expect(policy.expiresAt).to.equal(0);
    expect(policy.revoked).to.equal(false);
  });

  it("policy expiry is active at expiresAt and inactive at expiresAt plus one", async () => {
    await registry.connect(registrar).registerAgent(agentId, 100n, metadataHash);
    await registry.connect(registrar).anchorPolicy(agentId, policyHash, 1);
    const expiresAt = (await ethers.provider.getBlock("latest"))!.timestamp + 100;
    await registry.connect(registrar).setPolicyExpiry(agentId, expiresAt);

    await time.increaseTo(expiresAt);
    expect((await ethers.provider.getBlock("latest"))!.timestamp).to.equal(expiresAt);
    expect(await registry.isPolicyActive(agentId)).to.equal(true);
    expect((await registry.getActivePolicy(agentId)).expiresAt).to.equal(expiresAt);

    await time.increaseTo(expiresAt + 1);
    expect((await ethers.provider.getBlock("latest"))!.timestamp).to.equal(expiresAt + 1);
    expect(await registry.isPolicyActive(agentId)).to.equal(false);
    await expect(registry.getActivePolicy(agentId))
      .to.be.revertedWith("Registry: no active policy");
  });

});
