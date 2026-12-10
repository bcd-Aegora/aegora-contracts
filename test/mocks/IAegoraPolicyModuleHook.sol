// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

interface IAegoraPolicyModuleHook {
    function onInstall(bytes calldata data) external;
    function preCheck(address msgSender, uint256 msgValue, bytes calldata msgData) external returns (bytes memory);
    function postCheck(bytes calldata hookData) external;
}
