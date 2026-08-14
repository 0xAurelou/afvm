// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {IERC20} from "./IERC20.sol";

/// @notice Minimal ERC-20 call wrappers that tolerate tokens with no return value.
library SafeTokenLib {
    error TokenCallFailed(address token, bytes data);

    function safeTransfer(IERC20 token, address recipient, uint256 amount) internal {
        _call(token, abi.encodeCall(IERC20.transfer, (recipient, amount)));
    }

    function safeTransferFrom(IERC20 token, address sender, address recipient, uint256 amount) internal {
        _call(token, abi.encodeCall(IERC20.transferFrom, (sender, recipient, amount)));
    }

    function forceApprove(IERC20 token, address spender, uint256 amount) internal {
        bytes memory callData = abi.encodeCall(IERC20.approve, (spender, amount));
        (bool success, bytes memory returnData) = address(token).call(callData);
        if (!_succeeded(success, returnData)) {
            _call(token, abi.encodeCall(IERC20.approve, (spender, 0)));
            _call(token, callData);
        }
    }

    function _call(IERC20 token, bytes memory data) private {
        (bool success, bytes memory returnData) = address(token).call(data);
        if (!_succeeded(success, returnData)) revert TokenCallFailed(address(token), data);
    }

    function _succeeded(bool success, bytes memory returnData) private pure returns (bool) {
        if (!success) return false;
        if (returnData.length == 0) return true;
        if (returnData.length != 32) return false;

        uint256 returned;
        assembly ("memory-safe") {
            returned := mload(add(returnData, 0x20))
        }
        return returned == 1;
    }
}
