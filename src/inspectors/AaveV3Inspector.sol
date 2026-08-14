// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {IAaveV3Pool} from "../adapters/IAaveV3Pool.sol";
import {IInspector} from "./IInspector.sol";

/// @notice Individual selectors make every account-data field independently capability-gated.
contract AaveV3Inspector is IInspector {
    IAaveV3Pool public immutable pool;

    constructor(IAaveV3Pool pool_) {
        pool = pool_;
    }

    function totalCollateralBase(bytes calldata params) external view returns (bytes32 result) {
        return bytes32(_accountData(_account(params), 0));
    }

    function totalDebtBase(bytes calldata params) external view returns (bytes32 result) {
        return bytes32(_accountData(_account(params), 1));
    }

    function availableBorrowsBase(bytes calldata params) external view returns (bytes32 result) {
        return bytes32(_accountData(_account(params), 2));
    }

    function healthFactor(bytes calldata params) external view returns (bytes32 result) {
        return bytes32(_accountData(_account(params), 5));
    }

    function _account(bytes calldata params) private pure returns (address) {
        return abi.decode(params, (address));
    }

    function _accountData(address account, uint256 index) private view returns (uint256 value) {
        (
            uint256 totalCollateral,
            uint256 totalDebt,
            uint256 availableBorrows,
            uint256 liquidationThreshold,
            uint256 ltv,
            uint256 health
        ) = pool.getUserAccountData(account);
        if (index == 0) return totalCollateral;
        if (index == 1) return totalDebt;
        if (index == 2) return availableBorrows;
        if (index == 3) return liquidationThreshold;
        if (index == 4) return ltv;
        return health;
    }

    // Retained solely to satisfy IInspector when a single generic inspect selector is desired.
    function inspect(bytes calldata) external pure returns (bytes32) {
        revert("use a field selector");
    }
}
