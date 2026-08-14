// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

/// @notice Protocol-specific state transition callable by the Executor.
interface IActionAdapter {
    function execute(bytes calldata params) external returns (bytes32 result);
}
