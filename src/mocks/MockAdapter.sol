// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {IActionAdapter} from "../adapters/IActionAdapter.sol";

contract MockAdapter is IActionAdapter {
    error ConfiguredRevert();

    bytes32 public result;
    bool public shouldRevert;
    bytes public lastParams;
    uint256 public callCount;

    function setResult(bytes32 result_) external {
        result = result_;
    }

    function setShouldRevert(bool shouldRevert_) external {
        shouldRevert = shouldRevert_;
    }

    function execute(bytes calldata params) external returns (bytes32) {
        if (shouldRevert) revert ConfiguredRevert();
        lastParams = params;
        ++callCount;
        return result;
    }
}
