// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @dev Burns `feeBaseUnits` from every transfer that moves value. Used to prove balance-delta accounting.
contract FeeOnTransferToken is ERC20 {
    uint256 public immutable feeBaseUnits;

    constructor(uint256 fee_) ERC20("FeeOnTransfer", "FOT") {
        feeBaseUnits = fee_;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function _update(address from, address to, uint256 value) internal override {
        if (from != address(0) && to != address(0) && value > feeBaseUnits) {
            super._update(from, address(0), feeBaseUnits);
            super._update(from, to, value - feeBaseUnits);
        } else {
            super._update(from, to, value);
        }
    }
}
