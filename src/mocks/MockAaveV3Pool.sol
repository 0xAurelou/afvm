// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {IAaveV3Pool} from "../adapters/IAaveV3Pool.sol";
import {IERC20} from "../adapters/IERC20.sol";
import {SafeTokenLib} from "../adapters/SafeTokenLib.sol";

/// @notice Simple accounting pool for adapter integration tests, not an Aave implementation.
contract MockAaveV3Pool is IAaveV3Pool {
    using SafeTokenLib for IERC20;

    mapping(address => uint256) public collateralOf;
    mapping(address => uint256) public debtOf;

    function supply(address asset, uint256 amount, address onBehalfOf, uint16) external {
        IERC20(asset).safeTransferFrom(msg.sender, address(this), amount);
        collateralOf[onBehalfOf] += amount;
    }

    function borrow(address asset, uint256 amount, uint256, uint16, address onBehalfOf) external {
        debtOf[onBehalfOf] += amount;
        IERC20(asset).safeTransfer(msg.sender, amount);
    }

    function repay(address asset, uint256 amount, uint256, address onBehalfOf) external returns (uint256) {
        uint256 repaid = amount > debtOf[onBehalfOf] ? debtOf[onBehalfOf] : amount;
        IERC20(asset).safeTransferFrom(msg.sender, address(this), repaid);
        debtOf[onBehalfOf] -= repaid;
        return repaid;
    }

    function getUserAccountData(address user)
        external
        view
        returns (uint256, uint256, uint256, uint256, uint256, uint256)
    {
        uint256 collateral = collateralOf[user];
        uint256 debt = debtOf[user];
        uint256 available = collateral > debt ? collateral - debt : 0;
        uint256 health = debt == 0 ? type(uint256).max : (collateral * 1e18) / debt;
        return (collateral, debt, available, 8_000, 7_500, health);
    }
}
