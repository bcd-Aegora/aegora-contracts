import { expect } from "chai";
import { ethers } from "hardhat";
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
});
