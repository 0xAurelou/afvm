// SPDX-License-Identifier: MIT

pragma solidity ^0.8.33;

/// @notice Protocol-neutral, quote-denominated account view for higher-level financial constraints.
interface IBalanceSheetInspector {
    function totalAssets(address account) external view returns (uint256);

    function totalLiabilities(address account) external view returns (uint256);

    function nav(address account) external view returns (uint256);

    function grossExposure(address account) external view returns (uint256);
}
