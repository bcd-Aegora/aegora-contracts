import { expect } from "chai";
import { ethers } from "hardhat";
import { time } from "@nomicfoundation/hardhat-network-helpers";
import { AegoraPaymentManager } from "../typechain-types";
import { HardhatEthersSigner } from "@nomicfoundation/hardhat-ethers/signers";

describe("AegoraPaymentManager", () => {
  const paymentId = ethers.id("payment-1");
  const agentId = ethers.id("agent-1");
  const policyHash = ethers.id("policy-v1");
  const approvalRef = ethers.ZeroHash;

  let manager: AegoraPaymentManager;
  let admin: HardhatEthersSigner;
  let authorizer: HardhatEthersSigner;
  let settler: HardhatEthersSigner;
  let stranger: HardhatEthersSigner;
  let payTo: HardhatEthersSigner;
  let asset: HardhatEthersSigner;

  const amount = 50_000n;

  beforeEach(async () => {
    [admin, authorizer, settler, stranger, payTo, asset] = await ethers.getSigners();
    const factory = await ethers.getContractFactory("AegoraPaymentManager");
    manager = await factory.deploy(admin.address);
    await manager.waitForDeployment();

    const AUTHORIZER_ROLE = await manager.AUTHORIZER_ROLE();
    const SETTLER_ROLE = await manager.SETTLER_ROLE();
    await manager.grantRole(AUTHORIZER_ROLE, authorizer.address);
    await manager.grantRole(SETTLER_ROLE, settler.address);
  });

  async function authorize(overrides: Partial<{
    paymentId: string;
    amount: bigint;
    expiresAt: number;
    payTo: string;
  }> = {}) {
    const expiresAt = overrides.expiresAt ?? (await time.latest()) + 3600;
    return manager.connect(authorizer).authorize(
      overrides.paymentId ?? paymentId,
      agentId,
      overrides.payTo ?? payTo.address,
      asset.address,
      overrides.amount ?? amount,
      policyHash,
      1,
      approvalRef,
      expiresAt,
    );
  }

  it("records a bound authorization", async () => {
    await expect(authorize()).to.emit(manager, "AuthorizationRecorded");
    const auth = await manager.getAuthorization(paymentId);
    expect(auth.status).to.equal(1); // Authorized
    expect(auth.amountBaseUnits).to.equal(amount);
    expect(auth.payTo).to.equal(payTo.address);
  });

  it("rejects unauthorized authorize caller", async () => {
    const expiresAt = (await time.latest()) + 3600;
    await expect(
      manager
        .connect(stranger)
        .authorize(
          paymentId,
          agentId,
          payTo.address,
          asset.address,
          amount,
          policyHash,
          1,
          approvalRef,
          expiresAt,
        ),
    ).to.be.revertedWithCustomError(manager, "AccessControlUnauthorizedAccount");
  });

  it("rejects zero addresses and zero amount", async () => {
    const expiresAt = (await time.latest()) + 3600;
    await expect(
      manager
        .connect(authorizer)
        .authorize(
          paymentId,
          agentId,
          ethers.ZeroAddress,
          asset.address,
          amount,
          policyHash,
          1,
          approvalRef,
          expiresAt,
        ),
    ).to.be.revertedWith("PaymentManager: zero payTo");

    await expect(
      manager
        .connect(authorizer)
        .authorize(
          paymentId,
          agentId,
          payTo.address,
          asset.address,
          0,
          policyHash,
          1,
          approvalRef,
          expiresAt,
        ),
    ).to.be.revertedWith("PaymentManager: zero amount");
  });

  it("prevents paymentId replay on authorize", async () => {
    await authorize();
    await expect(authorize()).to.be.revertedWith("PaymentManager: paymentId used");
  });

  it("rejects amount/recipient mismatch on consume", async () => {
    await authorize();
    await expect(
      manager
        .connect(settler)
        .consume(paymentId, agentId, payTo.address, asset.address, amount + 1n),
    ).to.be.revertedWith("PaymentManager: amount mismatch");

    await expect(
      manager
        .connect(settler)
        .consume(paymentId, agentId, stranger.address, asset.address, amount),
    ).to.be.revertedWith("PaymentManager: payTo mismatch");
  });

  it("rejects unauthorized settler", async () => {
    await authorize();
    await expect(
      manager
        .connect(stranger)
        .consume(paymentId, agentId, payTo.address, asset.address, amount),
    ).to.be.revertedWithCustomError(manager, "AccessControlUnauthorizedAccount");
  });

  it("consumes once and blocks replay", async () => {
    await authorize();
    expect(
      await manager.isReadyForSettlement(
        paymentId,
        agentId,
        payTo.address,
        asset.address,
        amount,
      ),
    ).to.equal(true);

    await expect(
      manager
        .connect(settler)
        .consume(paymentId, agentId, payTo.address, asset.address, amount),
    ).to.emit(manager, "AuthorizationConsumed");

    await expect(
      manager
        .connect(settler)
        .consume(paymentId, agentId, payTo.address, asset.address, amount),
    ).to.be.revertedWith("PaymentManager: not authorized");
  });

  it("rejects consume after expiry", async () => {
    const expiresAt = (await time.latest()) + 10;
    await authorize({ expiresAt });
    await time.increaseTo(expiresAt + 1);
    await expect(
      manager
        .connect(settler)
        .consume(paymentId, agentId, payTo.address, asset.address, amount),
    ).to.be.revertedWith("PaymentManager: expired");
  });

  it("rejects consume when paused", async () => {
    await authorize();
    await manager.connect(admin).pause();
    await expect(
      manager
        .connect(settler)
        .consume(paymentId, agentId, payTo.address, asset.address, amount),
    ).to.be.revertedWithCustomError(manager, "EnforcedPause");
  });

  it("allows revoke before consume", async () => {
    await authorize();
    await expect(manager.connect(authorizer).revoke(paymentId)).to.emit(
      manager,
      "AuthorizationRevoked",
    );
    await expect(
      manager
        .connect(settler)
        .consume(paymentId, agentId, payTo.address, asset.address, amount),
    ).to.be.revertedWith("PaymentManager: not authorized");
  });
});
