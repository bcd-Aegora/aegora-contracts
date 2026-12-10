// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {MockERC20} from "../../script/mocks/MockERC20.sol";
import {FeeOnTransferToken} from "../mocks/FeeOnTransferToken.sol";

contract MockTokensTest is Test {
    function test_mockUsdcHasSixDecimals() public {
        MockERC20 usdc = new MockERC20("Mock USDC", "mUSDC", 6);
        assertEq(usdc.decimals(), 6);
    }

    function test_feeOnTransferReducesReceivedAmount() public {
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        FeeOnTransferToken fot = new FeeOnTransferToken(10);
        fot.mint(alice, 1_000);
        vm.prank(alice);
        fot.transfer(bob, 100);
        assertEq(fot.balanceOf(bob), 90);
    }
}
