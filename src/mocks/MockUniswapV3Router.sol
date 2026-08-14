// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {IERC20} from "../adapters/IERC20.sol";
import {IUniswapV3Router} from "../adapters/IUniswapV3Router.sol";
import {SafeTokenLib} from "../adapters/SafeTokenLib.sol";

/// @notice Fixed-rate router used to exercise adapter balance-delta protections.
contract MockUniswapV3Router is IUniswapV3Router {
    using SafeTokenLib for IERC20;

    error Expired(uint256 deadline);
    error TooLittleReceived(uint256 minimum, uint256 actual);

    uint256 public immutable rateX18;

    constructor(uint256 rateX18_) {
        rateX18 = rateX18_;
    }

    function factory() external view returns (address) {
        return address(this);
    }

    function WETH9() external view returns (address) {
        return address(this);
    }

    function exactInputSingle(ExactInputSingleParams calldata params) external payable returns (uint256 amountOut) {
        if (params.deadline < block.timestamp) revert Expired(params.deadline);
        IERC20(params.tokenIn).safeTransferFrom(msg.sender, address(this), params.amountIn);
        amountOut = (params.amountIn * rateX18) / 1e18;
        if (amountOut < params.amountOutMinimum) revert TooLittleReceived(params.amountOutMinimum, amountOut);
        IERC20(params.tokenOut).safeTransfer(params.recipient, amountOut);
    }
}
