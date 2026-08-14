// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {IERC20} from "../adapters/IERC20.sol";
import {IInspector} from "./IInspector.sol";

contract ERC20BalanceInspector is IInspector {
    struct BalanceParams {
        address token;
        address account;
    }

    function inspect(bytes calldata params) external view returns (bytes32 result) {
        BalanceParams memory balanceParams = abi.decode(params, (BalanceParams));
        return bytes32(IERC20(balanceParams.token).balanceOf(balanceParams.account));
    }
}
