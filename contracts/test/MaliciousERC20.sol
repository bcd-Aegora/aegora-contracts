// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

interface IReentrantVault {
    function deposit(bytes32 agentId, uint256 amount) external;
    function withdraw(bytes32 agentId, address to, uint256 amount) external;
    function executePayment(bytes32 paymentId, bytes32 agentId, address payTo, uint256 amount) external;
}

contract MaliciousERC20 is ERC20 {
    enum Callback {
        None,
        Deposit,
        Withdraw,
        Execute
    }

    Callback public callback;
    IReentrantVault public vault;
    bytes32 public callbackAgent;
    bytes32 public callbackPayment;

    constructor() ERC20("Malicious Token", "EVIL") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function setCallback(address vaultAddress, Callback callback_, bytes32 agentId, bytes32 paymentId) external {
        vault = IReentrantVault(vaultAddress);
        callback = callback_;
        callbackAgent = agentId;
        callbackPayment = paymentId;
    }

    function clearCallback() external {
        callback = Callback.None;
    }

    function transfer(address to, uint256 amount) public override returns (bool) {
        bool ok = super.transfer(to, amount);
        if (callback == Callback.Withdraw) {
            vault.withdraw(callbackAgent, address(this), 1);
        } else if (callback == Callback.Execute) {
            vault.executePayment(callbackPayment, callbackAgent, address(this), amount);
        }
        return ok;
    }

    function transferFrom(address from, address to, uint256 amount)
        public
        override
        returns (bool)
    {
        bool ok = super.transferFrom(from, to, amount);
        if (callback == Callback.Deposit) {
            vault.deposit(callbackAgent, 1);
        }
        return ok;
    }
}
