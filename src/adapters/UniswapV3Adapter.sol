// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {IERC20} from "./IERC20.sol";
import {IUniswapV3Router} from "./IUniswapV3Router.sol";
import {SafeTokenLib} from "./SafeTokenLib.sol";

/// @notice Exact-input-single swaps where proceeds always return to the Executor.
contract UniswapV3Adapter {
    using SafeTokenLib for IERC20;

    error UnauthorizedExecutor(address caller);
    error InexactTransfer(uint256 expected, uint256 received);
    error MinimumAmountOut(uint256 minimum, uint256 received);
    error ZeroAddress();
    error IdenticalTokens(address token);

    struct SwapParams {
        address tokenIn;
        address tokenOut;
        uint24 fee;
        uint256 amountIn;
        uint256 minAmountOut;
        uint256 deadline;
    }

    IUniswapV3Router public immutable router;
    address public immutable executor;

    constructor(IUniswapV3Router router_, address executor_) {
        if (address(router_) == address(0) || executor_ == address(0)) revert ZeroAddress();
        router = router_;
        executor = executor_;
    }

    function exactInputSingle(bytes calldata params) external returns (bytes32 result) {
        if (msg.sender != executor) revert UnauthorizedExecutor(msg.sender);
        SwapParams memory swapParams = abi.decode(params, (SwapParams));
        if (swapParams.tokenIn == address(0) || swapParams.tokenOut == address(0)) revert ZeroAddress();
        if (swapParams.tokenIn == swapParams.tokenOut) revert IdenticalTokens(swapParams.tokenIn);
        IERC20 tokenIn = IERC20(swapParams.tokenIn);
        IERC20 tokenOut = IERC20(swapParams.tokenOut);

        uint256 inputBefore = tokenIn.balanceOf(address(this));
        tokenIn.safeTransferFrom(msg.sender, address(this), swapParams.amountIn);
        uint256 inputReceived = tokenIn.balanceOf(address(this)) - inputBefore;
        if (inputReceived != swapParams.amountIn) revert InexactTransfer(swapParams.amountIn, inputReceived);

        uint256 outputBefore = tokenOut.balanceOf(msg.sender);
        tokenIn.forceApprove(address(router), swapParams.amountIn);
        router.exactInputSingle(
            IUniswapV3Router.ExactInputSingleParams({
                tokenIn: swapParams.tokenIn,
                tokenOut: swapParams.tokenOut,
                fee: swapParams.fee,
                recipient: msg.sender,
                deadline: swapParams.deadline,
                amountIn: swapParams.amountIn,
                amountOutMinimum: swapParams.minAmountOut,
                sqrtPriceLimitX96: 0
            })
        );
        tokenIn.forceApprove(address(router), 0);

        uint256 inputSpent = inputBefore + inputReceived - tokenIn.balanceOf(address(this));
        if (inputSpent != swapParams.amountIn) revert InexactTransfer(swapParams.amountIn, inputSpent);

        uint256 received = tokenOut.balanceOf(msg.sender) - outputBefore;
        if (received < swapParams.minAmountOut) revert MinimumAmountOut(swapParams.minAmountOut, received);
        return bytes32(received);
    }
}
