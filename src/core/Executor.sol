// SPDX-License-Identifier: MIT

pragma solidity ^0.8.33;

import {CapabilityRegistry} from "./CapabilityRegistry.sol";
import {Capability, CapabilityKind, DataBinding, Instruction, Opcode, Program} from "./Types.sol";
import {
    ArithmeticUnderflow,
    AssertionEqualFailed,
    AssertionGteFailed,
    AssertionLteFailed,
    AddressHasNoCode,
    CapabilityCallFailed,
    CapabilityDisabled,
    CapabilityKindMismatch,
    DivisionByZero,
    ERC20OperationFailed,
    InvalidBinding,
    InvalidCapabilityReturn,
    InvalidRegisterIndex,
    Reentrancy,
    Unauthorized,
    UnknownCapability,
    ZeroAddress
} from "./Errors.sol";

interface IERC20Minimal {
    function approve(address spender, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
}

/// @notice Stateless (per execution) linear-program interpreter with allowlisted external capabilities.
contract Executor {
    uint256 private constant REGISTER_COUNT = 16;

    CapabilityRegistry public immutable registry;
    address public immutable owner;
    uint256 private _entered;

    event TokenApproved(address indexed token, address indexed spender, uint256 amount);
    event TokenRescued(address indexed token, address indexed to, uint256 amount);

    constructor(CapabilityRegistry registry_, address owner_) {
        if (address(registry_) == address(0) || owner_ == address(0)) revert ZeroAddress();
        registry = registry_;
        owner = owner_;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert Unauthorized(msg.sender);
        _;
    }

    modifier nonReentrant() {
        if (_entered != 0) revert Reentrancy();
        _entered = 1;
        _;
        _entered = 0;
    }

    function execute(Program calldata program) external onlyOwner nonReentrant returns (bytes32[16] memory registers) {
        uint256 instructionCount = program.instructions.length;
        for (uint256 i; i < instructionCount; ++i) {
            Instruction calldata instruction = program.instructions[i];

            if (instruction.opcode == Opcode.LOAD_CONST) {
                _validateRegister(instruction.output);
                registers[instruction.output] = abi.decode(instruction.data, (bytes32));
            } else if (instruction.opcode == Opcode.ADD) {
                _validateInputOutput(instruction.inputA, instruction.inputB, instruction.output);
                registers[instruction.output] =
                    bytes32(uint256(registers[instruction.inputA]) + uint256(registers[instruction.inputB]));
            } else if (instruction.opcode == Opcode.SUB) {
                _validateInputOutput(instruction.inputA, instruction.inputB, instruction.output);
                uint256 left = uint256(registers[instruction.inputA]);
                uint256 right = uint256(registers[instruction.inputB]);
                if (left < right) revert ArithmeticUnderflow();
                registers[instruction.output] = bytes32(left - right);
            } else if (instruction.opcode == Opcode.MUL) {
                _validateInputOutput(instruction.inputA, instruction.inputB, instruction.output);
                registers[instruction.output] =
                    bytes32(uint256(registers[instruction.inputA]) * uint256(registers[instruction.inputB]));
            } else if (instruction.opcode == Opcode.DIV) {
                _validateInputOutput(instruction.inputA, instruction.inputB, instruction.output);
                uint256 divisor = uint256(registers[instruction.inputB]);
                if (divisor == 0) revert DivisionByZero();
                registers[instruction.output] = bytes32(uint256(registers[instruction.inputA]) / divisor);
            } else if (instruction.opcode == Opcode.ASSERT_EQ) {
                _validateInputRegisters(instruction.inputA, instruction.inputB);
                bytes32 actual = registers[instruction.inputA];
                bytes32 expected = registers[instruction.inputB];
                if (actual != expected) revert AssertionEqualFailed(actual, expected);
            } else if (instruction.opcode == Opcode.ASSERT_GTE) {
                _validateInputRegisters(instruction.inputA, instruction.inputB);
                uint256 actual = uint256(registers[instruction.inputA]);
                uint256 expected = uint256(registers[instruction.inputB]);
                if (actual < expected) revert AssertionGteFailed(actual, expected);
            } else if (instruction.opcode == Opcode.ASSERT_LTE) {
                _validateInputRegisters(instruction.inputA, instruction.inputB);
                uint256 actual = uint256(registers[instruction.inputA]);
                uint256 expected = uint256(registers[instruction.inputB]);
                if (actual > expected) revert AssertionLteFailed(actual, expected);
            } else if (instruction.opcode == Opcode.EXEC) {
                _validateRegister(instruction.output);
                registers[instruction.output] = _invoke(instruction, registers, CapabilityKind.ACTION);
            } else if (instruction.opcode == Opcode.INSPECT) {
                _validateRegister(instruction.output);
                registers[instruction.output] = _invoke(instruction, registers, CapabilityKind.INSPECTOR);
            }
        }
    }

    /// @notice Configure a token allowance held by this executor for an approved external adapter.
    function approveToken(address token, address spender, uint256 amount) external onlyOwner {
        if (token == address(0) || spender == address(0)) revert ZeroAddress();
        _safeTokenCall(token, abi.encodeCall(IERC20Minimal.approve, (spender, amount)));
        emit TokenApproved(token, spender, amount);
    }

    /// @notice Return a token held by this executor to a configured recipient.
    function rescueToken(address token, address to, uint256 amount) external onlyOwner {
        if (token == address(0) || to == address(0)) revert ZeroAddress();
        _safeTokenCall(token, abi.encodeCall(IERC20Minimal.transfer, (to, amount)));
        emit TokenRescued(token, to, amount);
    }

    function _invoke(Instruction calldata instruction, bytes32[16] memory registers, CapabilityKind expectedKind)
        private
        returns (bytes32 result)
    {
        Capability memory capability = registry.getCapability(instruction.capability);
        if (capability.adapter == address(0)) revert UnknownCapability(instruction.capability);
        if (!capability.enabled) revert CapabilityDisabled(instruction.capability);
        if (capability.kind != expectedKind) {
            revert CapabilityKindMismatch(instruction.capability, uint8(expectedKind), uint8(capability.kind));
        }

        (bytes memory params, DataBinding[] memory bindings) = abi.decode(instruction.data, (bytes, DataBinding[]));
        uint256 bindingCount = bindings.length;
        for (uint256 i; i < bindingCount; ++i) {
            DataBinding memory binding = bindings[i];
            _validateRegister(binding.registerIndex);
            uint256 offset = binding.offset;
            if (offset % 32 != 0 || offset + 32 > params.length) revert InvalidBinding(binding.offset, params.length);
            bytes32 registerValue = registers[binding.registerIndex];
            assembly ("memory-safe") {
                mstore(add(add(params, 0x20), offset), registerValue)
            }
        }

        bytes memory callData = abi.encodeWithSelector(capability.selector, params);
        bool success;
        bytes memory returnData;
        if (expectedKind == CapabilityKind.ACTION) {
            (success, returnData) = capability.adapter.call(callData);
        } else {
            (success, returnData) = capability.adapter.staticcall(callData);
        }
        if (!success) _revertExternal(instruction.capability, returnData);
        if (returnData.length != 32) revert InvalidCapabilityReturn(instruction.capability, returnData.length);
        result = abi.decode(returnData, (bytes32));
    }

    function _safeTokenCall(address token, bytes memory callData) private {
        if (token.code.length == 0) revert AddressHasNoCode(token);
        (bool success, bytes memory returnData) = token.call(callData);
        if (!success || (returnData.length != 0 && (returnData.length != 32 || !abi.decode(returnData, (bool))))) {
            revert ERC20OperationFailed(token);
        }
    }

    function _revertExternal(uint16 capabilityId, bytes memory returnData) private pure {
        if (returnData.length == 0) revert CapabilityCallFailed(capabilityId);
        assembly ("memory-safe") {
            revert(add(returnData, 0x20), mload(returnData))
        }
    }

    function _validateInputOutput(uint8 inputA, uint8 inputB, uint8 output) private pure {
        _validateRegister(inputA);
        _validateRegister(inputB);
        _validateRegister(output);
    }

    function _validateInputRegisters(uint8 inputA, uint8 inputB) private pure {
        _validateRegister(inputA);
        _validateRegister(inputB);
    }

    function _validateRegister(uint8 registerIndex) private pure {
        if (registerIndex >= REGISTER_COUNT) revert InvalidRegisterIndex(registerIndex);
    }
}
