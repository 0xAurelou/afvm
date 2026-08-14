// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

/// @notice Protocol-specific read-only query callable by the Executor.
interface IInspector {
    function inspect(bytes calldata params) external view returns (bytes32 result);
}
