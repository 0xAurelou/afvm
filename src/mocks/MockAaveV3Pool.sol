// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {IAaveV3Pool} from "../adapters/IAaveV3Pool.sol";
import {IERC20} from "../adapters/IERC20.sol";
import {SafeTokenLib} from "../adapters/SafeTokenLib.sol";

interface IERC20Decimals {
    function decimals() external view returns (uint8);
}

/// @notice Simple accounting pool for adapter integration tests, not an Aave implementation.
contract MockAaveV3Pool is IAaveV3Pool {
    using SafeTokenLib for IERC20;

    uint256 private constant BASE_UNIT = 1e8;
    uint256 private constant LIQUIDATION_THRESHOLD_BPS = 8_000;

    function ADDRESSES_PROVIDER() external view returns (address) {
        return address(this);
    }

    mapping(address => uint256) public collateralOf;
    mapping(address => uint256) public debtOf;
    mapping(address => uint256) public collateralBaseOf;
    mapping(address => uint256) public debtBaseOf;
    mapping(address => uint256) public assetPriceBase;

    function setAssetPrice(address asset, uint256 priceBase) external {
        assetPriceBase[asset] = priceBase;
    }

    function supply(address asset, uint256 amount, address onBehalfOf, uint16) external {
        IERC20(asset).safeTransferFrom(msg.sender, address(this), amount);
        collateralOf[onBehalfOf] += amount;
        collateralBaseOf[onBehalfOf] += _baseValue(asset, amount);
    }

    function borrow(address asset, uint256 amount, uint256, uint16, address onBehalfOf) external {
        debtOf[onBehalfOf] += amount;
        debtBaseOf[onBehalfOf] += _baseValue(asset, amount);
        IERC20(asset).safeTransfer(msg.sender, amount);
    }

    function repay(address asset, uint256 amount, uint256, address onBehalfOf) external returns (uint256) {
        uint256 debtBefore = debtOf[onBehalfOf];
        uint256 repaid = amount > debtBefore ? debtBefore : amount;
        IERC20(asset).safeTransferFrom(msg.sender, address(this), repaid);
        uint256 repaidBase =
            repaid == debtBefore ? debtBaseOf[onBehalfOf] : (debtBaseOf[onBehalfOf] * repaid) / debtBefore;
        debtOf[onBehalfOf] = debtBefore - repaid;
        debtBaseOf[onBehalfOf] -= repaidBase;
        return repaid;
    }

    function getUserAccountData(address user)
        external
        view
        returns (uint256, uint256, uint256, uint256, uint256, uint256)
    {
        uint256 collateralBase = collateralBaseOf[user];
        uint256 debtBase = debtBaseOf[user];
        uint256 borrowCapacity = (collateralBase * 7_500) / 10_000;
        uint256 available = borrowCapacity > debtBase ? borrowCapacity - debtBase : 0;
        uint256 adjustedCollateral = (collateralBase * LIQUIDATION_THRESHOLD_BPS) / 10_000;
        uint256 health = debtBase == 0 ? type(uint256).max : (adjustedCollateral * 1e18) / debtBase;
        return (collateralBase, debtBase, available, LIQUIDATION_THRESHOLD_BPS, 7_500, health);
    }

    function _baseValue(address asset, uint256 amount) private view returns (uint256) {
        uint256 price = assetPriceBase[asset];
        if (price == 0) price = BASE_UNIT;
        uint256 unit = 10 ** IERC20Decimals(asset).decimals();
        return (amount * price) / unit;
    }
}
