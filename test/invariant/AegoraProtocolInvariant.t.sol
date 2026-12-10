// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {StdInvariant} from "forge-std/StdInvariant.sol";
import {console2} from "forge-std/console2.sol";
import {ProtocolFixture} from "../helpers/ProtocolFixture.sol";
import {AegoraHandler} from "./handlers/AegoraHandler.sol";

contract AegoraProtocolInvariantTest is StdInvariant, ProtocolFixture {
    AegoraHandler internal handler;

    function setUp() public {
        _deployCore();
        handler = new AegoraHandler(this);
        targetContract(address(handler));
        vm.prank(fundManager);
        vault.setDailyLimit(AGENT, address(usdc), 1_500e6);
        for (uint256 i; i < 15; ++i) {
            if (i % 10 == 0) handler.deposit(1_000e6);
            handler.authorizeAutonomous(100e6);
            handler.execute(i);
        }
        handler.authorizeAutonomous(100e6);
        handler.execute(15);
    }

    function afterInvariant() public view {
        console2.log("--- handler action stats ---");
        console2.log("deposit", handler.ghost_attempt_deposit(), handler.ghost_success_deposit());
        console2.log(
            "authorizeAutonomous",
            handler.ghost_attempt_authorizeAutonomous(),
            handler.ghost_success_authorizeAutonomous()
        );
        console2.log(
            "authorizeUnsignedAboveAutonomous",
            handler.ghost_attempt_authorizeUnsignedAboveAutonomous(),
            handler.ghost_success_authorizeUnsignedAboveAutonomous()
        );
        console2.log("execute", handler.ghost_attempt_execute(), handler.ghost_success_execute());
        console2.log("replay", handler.ghost_attempt_replay(), handler.ghost_success_replay());
        console2.log("revokeAgent", handler.ghost_attempt_revokeAgent(), handler.ghost_success_revokeAgent());
        console2.log("pauseAgent", handler.ghost_attempt_pauseAgent(), handler.ghost_success_pauseAgent());
        console2.log("withdraw", handler.ghost_attempt_withdraw(), handler.ghost_success_withdraw());
    }

    /// @notice Invariant 1 (spec §6): vault solvency. Tracked balances never exceed what the vault holds.
    function invariant_vaultSolvency() public view {
        uint256 agents = handler.agentCount();
        for (uint256 i; i < agents; ++i) {
            bytes32 agentId = handler.agentAt(i);
            assertLe(vault.balanceOf(agentId, address(usdc)), usdc.balanceOf(address(vault)));
        }
    }

    /// @notice Invariant 2: daily spend never exceeds the cap. Refunds never reset spend.
    function invariant_dailyCapIntegrity() public view {
        uint256 agents = handler.agentCount();
        for (uint256 i; i < agents; ++i) {
            bytes32 agentId = handler.agentAt(i);
            assertLe(vault.spentToday(agentId, address(usdc)), vault.dailyLimitOf(agentId, address(usdc)));
        }
    }

    /// @notice Invariant 2b: on-chain daily counter matches handler ledger of successful settlements per agent.
    function invariant_dailySpendMatchesLedger() public view {
        uint256 day = block.timestamp / 1 days;
        uint256 agents = handler.agentCount();
        for (uint256 i; i < agents; ++i) {
            bytes32 agentId = handler.agentAt(i);
            assertEq(vault.spentToday(agentId, address(usdc)), handler.ghost_settledOnDayForAgent(agentId, day));
        }
    }

    /// @notice Invariant 3: no settled payment exceeds the hard limit.
    function invariant_hardLimitCeiling() public view {
        assertLe(handler.ghost_maxSettledAmount(), HARD_LIMIT);
    }

    /// @notice Invariant 4: no payment above the autonomous limit settles without valid approvals.
    function invariant_approvalGateIntegrity() public view {
        assertEq(handler.ghost_unapprovedAboveAutonomousSettled(), 0);
    }

    /// @notice Invariant 5: no revoked or paused agent settles through the vault.
    function invariant_killSwitchFinality() public view {
        assertEq(handler.ghost_settledWhileRevoked(), 0);
    }

    /// @notice Invariant 6: no payment ID is consumed more than once.
    function invariant_replayImpossible() public view {
        uint256 n = handler.paymentIdCount();
        for (uint256 i; i < n; ++i) {
            bytes32 id = handler.paymentIdAt(i);
            assertLe(handler.ghost_consumedCount(id), 1);
        }
    }

    /// @dev Scripted smoke test: handler actions can settle at least one payment (invariants are non-vacuous).
    function test_handlerCanSettle() public {
        assertGe(handler.ghost_settledCount(), 15);
        assertGt(handler.ghost_capHits(), 0);
    }

    /// @dev Regression: after revoke rotates the active agent, settlement attempts keep succeeding.
    function test_handlerKeepsSettlingAfterRevoke() public {
        AegoraHandler h = new AegoraHandler(this);
        h.deposit(1_000e6);
        for (uint256 i; i < 5; ++i) {
            h.authorizeAutonomous(50e6);
        }
        h.revokeAgent();
        h.deposit(2_000e6);

        uint256 successesBefore = h.ghost_success_execute();
        uint256 attemptsBefore = h.ghost_attempt_execute();

        for (uint256 i; i < 20; ++i) {
            h.authorizeAutonomous(50e6);
            h.execute(h.paymentIdCount() - 1);
        }

        uint256 attempts = h.ghost_attempt_execute() - attemptsBefore;
        uint256 successes = h.ghost_success_execute() - successesBefore;
        assertEq(attempts, 20);
        assertGe(successes, 15);
    }
}
