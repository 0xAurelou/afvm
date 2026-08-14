// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

/// @notice Stable capability IDs deployed by the v0 Financial VM registry.
/// @dev Keep these values aligned with the SDK's default capability catalog.
library CapabilityIds {
    uint16 internal constant ERC20_TRANSFER = 1;

    uint16 internal constant ERC20_BALANCE = 10;
    uint16 internal constant ETH_BALANCE = 11;

    uint16 internal constant AAVE_SUPPLY = 100;
    uint16 internal constant AAVE_BORROW = 101;
    uint16 internal constant AAVE_REPAY = 102;

    uint16 internal constant AAVE_HEALTH_FACTOR = 110;
    uint16 internal constant AAVE_TOTAL_COLLATERAL_BASE = 111;
    uint16 internal constant AAVE_TOTAL_DEBT_BASE = 112;
    uint16 internal constant AAVE_AVAILABLE_BORROWS_BASE = 113;

    uint16 internal constant UNISWAP_EXACT_INPUT_SINGLE = 200;
}
