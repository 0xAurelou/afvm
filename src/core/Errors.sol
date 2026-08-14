// SPDX-License-Identifier: MIT

pragma solidity ^0.8.33;

error Unauthorized(address caller);
error ZeroAddress();
error AddressHasNoCode(address account);
error ZeroSelector();
error UnknownCapability(uint16 capabilityId);
error CapabilityDisabled(uint16 capabilityId);
error CapabilityKindMismatch(uint16 capabilityId, uint8 expectedKind, uint8 actualKind);
error InvalidRegisterIndex(uint8 registerIndex);
error InvalidBinding(uint16 offset, uint256 paramsLength);
error ArithmeticUnderflow();
error DivisionByZero();
error AssertionEqualFailed(bytes32 actual, bytes32 expected);
error AssertionGteFailed(uint256 actual, uint256 expected);
error AssertionLteFailed(uint256 actual, uint256 expected);
error CapabilityCallFailed(uint16 capabilityId);
error InvalidCapabilityReturn(uint16 capabilityId, uint256 returnDataLength);
error Reentrancy();
error ERC20OperationFailed(address token);
