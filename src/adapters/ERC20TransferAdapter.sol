// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {IActionAdapter} from "./IActionAdapter.sol";
import {IERC20} from "./IERC20.sol";
import {SafeTokenLib} from "./SafeTokenLib.sol";

/// @notice Moves an exact ERC-20 amount from the Executor to a recipient.
contract ERC20TransferAdapter is IActionAdapter {
    using SafeTokenLib for IERC20;

    error InexactTransfer(uint256 expected, uint256 received);
    error ZeroAddress();

    struct TransferParams {
        address token;
        uint256 amount;
        address recipient;
    }

    function execute(bytes calldata params) external returns (bytes32 result) {
        TransferParams memory transferParams = abi.decode(params, (TransferParams));
        if (transferParams.token == address(0) || transferParams.recipient == address(0)) revert ZeroAddress();
        IERC20 token = IERC20(transferParams.token);
        uint256 beforeBalance = token.balanceOf(transferParams.recipient);

        token.safeTransferFrom(msg.sender, transferParams.recipient, transferParams.amount);

        uint256 received = token.balanceOf(transferParams.recipient) - beforeBalance;
        if (received != transferParams.amount) revert InexactTransfer(transferParams.amount, received);
        return bytes32(transferParams.amount);
    }
}
