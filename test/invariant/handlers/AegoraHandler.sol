// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {ProtocolFixture} from "../../helpers/ProtocolFixture.sol";
import {IAegoraPaymentManager} from "../../../src/interfaces/IAegoraPaymentManager.sol";
import {AegoraSpendVault} from "../../../src/AegoraSpendVault.sol";

/// @dev Bounded random actions. Ghost variables record what actually happened so invariants can assert on it.
contract AegoraHandler is Test {
    ProtocolFixture internal f;

    uint256 public ghost_settledCount;
    uint256 public ghost_capHits;
    mapping(uint256 day => uint256) public ghost_settledOnDay;
    uint256 public ghost_unapprovedAboveAutonomousSettled;
    uint256 public ghost_settledWhileRevoked;
    uint256 public ghost_maxSettledAmount;
    mapping(bytes32 => uint256) public ghost_consumedCount;
    uint256 public ghost_nextId;

    bytes32[] internal _paymentIds;
    bool public agentRevoked;
    bool public agentPaused;

    constructor(ProtocolFixture fixture_) {
        f = fixture_;
    }

    function deposit(uint64 rawAmount) external {
        uint256 amount = bound(uint256(rawAmount), 1, 1_000e6);
        f.usdc().mint(address(this), amount);
        f.usdc().approve(address(f.vault()), amount);
        try f.vault().deposit(f.AGENT(), address(f.usdc()), amount) {} catch {}
    }

    function authorizeAutonomous(uint64 rawAmount) external {
        uint256 amount = bound(uint256(rawAmount), 1, f.AUTONOMOUS_LIMIT());
        bytes32 id = keccak256(abi.encode("inv", ghost_nextId++));
        _paymentIds.push(id);
        try f.authorizeAutonomousPublic(id, amount) {} catch {}
    }

    function authorizeUnsignedAboveAutonomous(uint64 rawAmount) external {
        uint256 amount = bound(uint256(rawAmount), f.AUTONOMOUS_LIMIT() + 1, f.HARD_LIMIT());
        bytes32 id = keccak256(abi.encode("unsigned", ghost_nextId++));
        try f.authorizeWithoutApprovalsPublic(id, amount) {
            ghost_unapprovedAboveAutonomousSettled += 1;
        } catch {}
    }

    function execute(uint256 index) external {
        if (_paymentIds.length == 0) return;
        bytes32 id = _paymentIds[index % _paymentIds.length];
        IAegoraPaymentManager.Authorization memory a = f.pm().getAuthorization(id);
        if (a.status != IAegoraPaymentManager.AuthStatus.Authorized) return;
        try f.executePaymentPublic(id, a.amountBaseUnits) {
            ghost_settledCount += 1;
            ghost_consumedCount[id] += 1;
            ghost_settledOnDay[block.timestamp / 1 days] += a.amountBaseUnits;
            if (agentRevoked || agentPaused) ghost_settledWhileRevoked += 1;
            if (a.amountBaseUnits > ghost_maxSettledAmount) ghost_maxSettledAmount = a.amountBaseUnits;
        } catch (bytes memory reason) {
            if (reason.length >= 4 && bytes4(reason) == AegoraSpendVault.DailyLimitExceeded.selector) {
                ghost_capHits += 1;
            }
        }
    }

    function replay(uint256 index) external {
        if (_paymentIds.length == 0) return;
        bytes32 id = _paymentIds[index % _paymentIds.length];
        IAegoraPaymentManager.Authorization memory a = f.pm().getAuthorization(id);
        try f.executePaymentPublic(id, a.amountBaseUnits) {
            ghost_settledCount += 1;
            ghost_consumedCount[id] += 1;
            ghost_settledOnDay[block.timestamp / 1 days] += a.amountBaseUnits;
        } catch (bytes memory reason) {
            if (reason.length >= 4 && bytes4(reason) == AegoraSpendVault.DailyLimitExceeded.selector) {
                ghost_capHits += 1;
            }
        }
    }

    function revokeAgent() external {
        if (agentRevoked) return;
        f.revokeAgentPublic();
        agentRevoked = true;
    }

    function pauseAgent() external {
        if (agentPaused || agentRevoked) return;
        f.pauseAgentPublic();
        agentPaused = true;
    }

    function withdraw(uint64 rawAmount) external {
        uint256 balance = f.vault().balanceOf(f.AGENT(), address(f.usdc()));
        if (balance == 0) return;
        uint256 amount = bound(uint256(rawAmount), 1, balance);
        f.withdrawPublic(amount);
    }

    function paymentIdCount() external view returns (uint256) {
        return _paymentIds.length;
    }

    function paymentIdAt(uint256 i) external view returns (bytes32) {
        return _paymentIds[i];
    }
}
