// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {StdInvariant} from "forge-std/StdInvariant.sol";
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

    /// @notice Invariant 1 (spec §6): vault solvency. Tracked balances never exceed what the vault holds.
    function invariant_vaultSolvency() public view {
        assertLe(vault.balanceOf(AGENT, address(usdc)), usdc.balanceOf(address(vault)));
    }

    /// @notice Invariant 2: daily spend never exceeds the cap. Refunds never reset spend.
    function invariant_dailyCapIntegrity() public view {
        assertLe(vault.spentToday(AGENT, address(usdc)), vault.dailyLimitOf(AGENT, address(usdc)));
    }

    /// @notice Invariant 2b: on-chain daily counter matches handler ledger of successful AGENT/USDC settlements.
    function invariant_dailySpendMatchesLedger() public view {
        uint256 day = block.timestamp / 1 days;
        assertEq(vault.spentToday(AGENT, address(usdc)), handler.ghost_settledOnDay(day));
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
}
