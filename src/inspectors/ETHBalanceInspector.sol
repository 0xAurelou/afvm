// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {IInspector} from "./IInspector.sol";

contract ETHBalanceInspector is IInspector {
    function inspect(bytes calldata params) external view returns (bytes32 result) {
        address account = abi.decode(params, (address));
        return bytes32(account.balance);
    }
}
