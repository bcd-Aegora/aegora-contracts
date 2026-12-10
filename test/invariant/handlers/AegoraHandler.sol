// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {ProtocolFixture} from "../../helpers/ProtocolFixture.sol";
import {IAegoraPaymentManager} from "../../../src/interfaces/IAegoraPaymentManager.sol";
import {AegoraSpendVault} from "../../../src/AegoraSpendVault.sol";

/// @dev Bounded random actions. Ghost variables record what actually happened so invariants can assert on it.
contract AegoraHandler is Test {
    uint256 internal constant MAX_AGENTS = 16;

    ProtocolFixture internal f;

    uint256 public ghost_settledCount;
    uint256 public ghost_capHits;
    mapping(uint256 day => uint256) public ghost_settledOnDay;
    mapping(bytes32 agentId => mapping(uint256 day => uint256)) public ghost_settledOnDayByAgent;
    uint256 public ghost_unapprovedAboveAutonomousSettled;
    uint256 public ghost_settledWhileRevoked;
    uint256 public ghost_maxSettledAmount;
    mapping(bytes32 => uint256) public ghost_consumedCount;
    uint256 public ghost_nextId;

    uint256 public ghost_attempt_deposit;
    uint256 public ghost_success_deposit;
    uint256 public ghost_attempt_authorizeAutonomous;
    uint256 public ghost_success_authorizeAutonomous;
    uint256 public ghost_attempt_authorizeUnsignedAboveAutonomous;
    uint256 public ghost_success_authorizeUnsignedAboveAutonomous;
    uint256 public ghost_attempt_execute;
    uint256 public ghost_success_execute;
    uint256 public ghost_attempt_replay;
    uint256 public ghost_success_replay;
    uint256 public ghost_attempt_revokeAgent;
    uint256 public ghost_success_revokeAgent;
    uint256 public ghost_attempt_pauseAgent;
    uint256 public ghost_success_pauseAgent;
    uint256 public ghost_attempt_withdraw;
    uint256 public ghost_success_withdraw;

    bytes32[] internal _paymentIds;
    bytes32[] internal _allAgents;
    bytes32 internal _activeAgent;
    uint256 internal _nextAgentSerial;
    mapping(bytes32 agentId => bool) internal _agentRevoked;
    mapping(bytes32 agentId => bool) internal _agentPaused;

    constructor(ProtocolFixture fixture_) {
        f = fixture_;
        _activeAgent = f.AGENT();
        _allAgents.push(_activeAgent);
        _nextAgentSerial = 1;
    }

    function activeAgent() external view returns (bytes32) {
        return _activeAgent;
    }

    function agentCount() external view returns (uint256) {
        return _allAgents.length;
    }

    function agentAt(uint256 index) external view returns (bytes32) {
        return _allAgents[index];
    }

    function ghost_settledOnDayForAgent(bytes32 agentId, uint256 day) external view returns (uint256) {
        return ghost_settledOnDayByAgent[agentId][day];
    }

    function _rotateActiveAgent() internal {
        if (_allAgents.length >= MAX_AGENTS) return;

        bytes32 newAgent = keccak256(abi.encode("invariant-agent", _nextAgentSerial++));
        f.registerInvariantAgentPublic(newAgent);
        _allAgents.push(newAgent);
        _activeAgent = newAgent;

        uint256 seedDeposit = 1_000e6;
        f.usdc().mint(address(this), seedDeposit);
        f.usdc().approve(address(f.vault()), seedDeposit);
        f.vault().deposit(_activeAgent, address(f.usdc()), seedDeposit);
    }

    function _recordSettlement(bytes32 agentId, bytes32 id, uint256 amountBaseUnits) internal {
        ghost_settledCount += 1;
        ghost_consumedCount[id] += 1;
        uint256 day = block.timestamp / 1 days;
        ghost_settledOnDay[day] += amountBaseUnits;
        ghost_settledOnDayByAgent[agentId][day] += amountBaseUnits;
        if (_agentRevoked[agentId] || _agentPaused[agentId]) {
            ghost_settledWhileRevoked += 1;
        }
        if (amountBaseUnits > ghost_maxSettledAmount) ghost_maxSettledAmount = amountBaseUnits;
    }

    function deposit(uint64 rawAmount) external {
        uint256 amount = bound(uint256(rawAmount), 1, 1_000e6);
        ghost_attempt_deposit += 1;
        f.usdc().mint(address(this), amount);
        f.usdc().approve(address(f.vault()), amount);
        try f.vault().deposit(_activeAgent, address(f.usdc()), amount) {
            ghost_success_deposit += 1;
        } catch {}
    }

    function authorizeAutonomous(uint64 rawAmount) external {
        uint256 amount = bound(uint256(rawAmount), 1, f.AUTONOMOUS_LIMIT());
        bytes32 id = keccak256(abi.encode("inv", address(this), ghost_nextId++));
        _paymentIds.push(id);
        ghost_attempt_authorizeAutonomous += 1;
        try f.authorizeAutonomousForAgentPublic(_activeAgent, id, amount) {
            ghost_success_authorizeAutonomous += 1;
        } catch {}
    }

    function authorizeUnsignedAboveAutonomous(uint64 rawAmount) external {
        uint256 amount = bound(uint256(rawAmount), f.AUTONOMOUS_LIMIT() + 1, f.HARD_LIMIT());
        bytes32 id = keccak256(abi.encode("unsigned", address(this), ghost_nextId++));
        ghost_attempt_authorizeUnsignedAboveAutonomous += 1;
        try f.authorizeWithoutApprovalsForAgentPublic(_activeAgent, id, amount) {
            ghost_success_authorizeUnsignedAboveAutonomous += 1;
            ghost_unapprovedAboveAutonomousSettled += 1;
        } catch {}
    }

    function execute(uint256 index) external {
        if (_paymentIds.length == 0) return;
        bytes32 id = _paymentIds[index % _paymentIds.length];
        IAegoraPaymentManager.Authorization memory a = f.pm().getAuthorization(id);
        if (a.status != IAegoraPaymentManager.AuthStatus.Authorized) return;
        bytes32 agentId = a.agentId;
        ghost_attempt_execute += 1;
        try f.executePaymentForAgentPublic(agentId, id, a.amountBaseUnits) {
            ghost_success_execute += 1;
            _recordSettlement(agentId, id, a.amountBaseUnits);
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
        bytes32 agentId = a.agentId;
        ghost_attempt_replay += 1;
        try f.executePaymentForAgentPublic(agentId, id, a.amountBaseUnits) {
            ghost_success_replay += 1;
            _recordSettlement(agentId, id, a.amountBaseUnits);
        } catch (bytes memory reason) {
            if (reason.length >= 4 && bytes4(reason) == AegoraSpendVault.DailyLimitExceeded.selector) {
                ghost_capHits += 1;
            }
        }
    }

    function revokeAgent() external {
        if (_agentRevoked[_activeAgent]) return;
        ghost_attempt_revokeAgent += 1;
        bytes32 revoked = _activeAgent;
        try f.revokeAgentForAgentPublic(revoked) {
            ghost_success_revokeAgent += 1;
            _agentRevoked[revoked] = true;
            _rotateActiveAgent();
        } catch {}
    }

    function pauseAgent() external {
        if (_agentPaused[_activeAgent] || _agentRevoked[_activeAgent]) return;
        ghost_attempt_pauseAgent += 1;
        bytes32 paused = _activeAgent;
        try f.pauseAgentForAgentPublic(paused) {
            ghost_success_pauseAgent += 1;
            _agentPaused[paused] = true;
            _rotateActiveAgent();
        } catch {}
    }

    function withdraw(uint64 rawAmount) external {
        uint256 balance = f.vault().balanceOf(_activeAgent, address(f.usdc()));
        if (balance == 0) return;
        uint256 amount = bound(uint256(rawAmount), 1, balance);
        ghost_attempt_withdraw += 1;
        try f.withdrawForAgentPublic(_activeAgent, amount) {
            ghost_success_withdraw += 1;
        } catch {}
    }

    function paymentIdCount() external view returns (uint256) {
        return _paymentIds.length;
    }

    function paymentIdAt(uint256 i) external view returns (bytes32) {
        return _paymentIds[i];
    }
}
