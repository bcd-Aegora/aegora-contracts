// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {MockERC20} from "../../script/mocks/MockERC20.sol";

/// @dev ERC-20 that moves an additional `extra` from the sender to `drainer` on every `transfer`.
contract DrainingToken is MockERC20 {
    address public immutable drainer;
    uint256 public extra;

    constructor(string memory name_, string memory symbol_, uint8 decimals_, address drainer_, uint256 extra_)
        MockERC20(name_, symbol_, decimals_)
    {
        drainer = drainer_;
        extra = extra_;
    }

    function transfer(address to, uint256 amount) public override returns (bool) {
        bool ok = super.transfer(to, amount);
        if (extra > 0) {
            _transfer(msg.sender, drainer, extra);
        }
        return ok;
    }
}
