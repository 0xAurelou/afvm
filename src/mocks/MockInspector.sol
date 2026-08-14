// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {IInspector} from "../inspectors/IInspector.sol";

contract MockInspector is IInspector {
    bytes32 public result;

    function setResult(bytes32 result_) external {
        result = result_;
    }

    function inspect(bytes calldata) external view returns (bytes32) {
        return result;
    }
}
