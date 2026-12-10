// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

contract MockTarget {
    uint256 public counter;

    function bump(uint256 by) external payable returns (uint256) {
        counter += by;
        return counter;
    }

    function fail() external payable {
        revert("MockTarget: fail");
    }

    receive() external payable {}
}
