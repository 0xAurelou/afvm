// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {IAaveV3Pool} from "./IAaveV3Pool.sol";
import {IERC20} from "./IERC20.sol";
import {SafeTokenLib} from "./SafeTokenLib.sol";

/// @notice Aave V3 actions. The adapter, rather than the Executor, owns the Aave position.
contract AaveV3Adapter {
    using SafeTokenLib for IERC20;

    error UnauthorizedExecutor(address caller);
    error InvalidOnBehalfOf(address onBehalfOf);
    error InexactTransfer(uint256 expected, uint256 received);
    error ZeroAddress();

    struct SupplyParams {
        address asset;
        uint256 amount;
        address onBehalfOf;
    }

    struct BorrowParams {
        address asset;
        uint256 amount;
        uint256 interestRateMode;
        address onBehalfOf;
    }

    struct RepayParams {
        address asset;
        uint256 amount;
        uint256 interestRateMode;
        address onBehalfOf;
    }

    IAaveV3Pool public immutable pool;
    address public immutable executor;

    constructor(IAaveV3Pool pool_, address executor_) {
        if (address(pool_) == address(0) || executor_ == address(0)) revert ZeroAddress();
        pool = pool_;
        executor = executor_;
    }

    function supply(bytes calldata params) external returns (bytes32 result) {
        _checkExecutor();
        SupplyParams memory supplyParams = abi.decode(params, (SupplyParams));
        _checkOnBehalfOf(supplyParams.onBehalfOf);
        if (supplyParams.asset == address(0)) revert ZeroAddress();
        IERC20 asset = IERC20(supplyParams.asset);
        uint256 beforeBalance = asset.balanceOf(address(this));
        asset.safeTransferFrom(msg.sender, address(this), supplyParams.amount);
        uint256 received = asset.balanceOf(address(this)) - beforeBalance;
        if (received != supplyParams.amount) revert InexactTransfer(supplyParams.amount, received);

        asset.forceApprove(address(pool), supplyParams.amount);
        pool.supply(supplyParams.asset, supplyParams.amount, address(this), 0);
        asset.forceApprove(address(pool), 0);
        return bytes32(supplyParams.amount);
    }

    function borrow(bytes calldata params) external returns (bytes32 result) {
        _checkExecutor();
        BorrowParams memory borrowParams = abi.decode(params, (BorrowParams));
        _checkOnBehalfOf(borrowParams.onBehalfOf);
        if (borrowParams.asset == address(0)) revert ZeroAddress();
        IERC20 asset = IERC20(borrowParams.asset);
        uint256 executorBalanceBefore = asset.balanceOf(msg.sender);
        uint256 adapterBalanceBefore = asset.balanceOf(address(this));

        pool.borrow(borrowParams.asset, borrowParams.amount, borrowParams.interestRateMode, 0, address(this));
        uint256 borrowed = asset.balanceOf(address(this)) - adapterBalanceBefore;
        if (borrowed != borrowParams.amount) revert InexactTransfer(borrowParams.amount, borrowed);
        asset.safeTransfer(msg.sender, borrowParams.amount);

        uint256 received = asset.balanceOf(msg.sender) - executorBalanceBefore;
        if (received != borrowed) revert InexactTransfer(borrowed, received);
        return bytes32(received);
    }

    function repay(bytes calldata params) external returns (bytes32 result) {
        _checkExecutor();
        RepayParams memory repayParams = abi.decode(params, (RepayParams));
        _checkOnBehalfOf(repayParams.onBehalfOf);
        if (repayParams.asset == address(0)) revert ZeroAddress();
        IERC20 asset = IERC20(repayParams.asset);
        uint256 beforeBalance = asset.balanceOf(address(this));
        asset.safeTransferFrom(msg.sender, address(this), repayParams.amount);
        uint256 received = asset.balanceOf(address(this)) - beforeBalance;
        if (received != repayParams.amount) revert InexactTransfer(repayParams.amount, received);

        asset.forceApprove(address(pool), repayParams.amount);
        uint256 repaid = pool.repay(repayParams.asset, repayParams.amount, repayParams.interestRateMode, address(this));
        asset.forceApprove(address(pool), 0);
        uint256 afterRepayBalance = asset.balanceOf(address(this));
        uint256 spent = beforeBalance + received - afterRepayBalance;
        if (spent != repaid) revert InexactTransfer(repaid, spent);
        uint256 refund = received - repaid;
        if (refund != 0) asset.safeTransfer(msg.sender, refund);
        return bytes32(repaid);
    }

    function _checkExecutor() private view {
        if (msg.sender != executor) revert UnauthorizedExecutor(msg.sender);
    }

    function _checkOnBehalfOf(address onBehalfOf) private view {
        if (onBehalfOf != address(0) && onBehalfOf != address(this)) revert InvalidOnBehalfOf(onBehalfOf);
    }
}
