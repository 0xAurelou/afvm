// SPDX-License-Identifier: MIT

pragma solidity ^0.8.33;

import {Test, stdError} from "forge-std/Test.sol";
import {CapabilityRegistry} from "../../src/core/CapabilityRegistry.sol";
import {Executor} from "../../src/core/Executor.sol";
import {CapabilityKind, DataBinding, Instruction, Opcode, Program} from "../../src/core/Types.sol";
import {
    ArithmeticUnderflow,
    AssertionGteFailed,
    AssertionLteFailed,
    InvalidBinding,
    InvalidCapabilityReturn
} from "../../src/core/Errors.sol";

contract OpcodeCoverageTest is Test {
    CapabilityRegistry internal registry;
    Executor internal executor;
    OpcodeCapability internal capability;

    function setUp() public {
        registry = new CapabilityRegistry(address(this));
        executor = new Executor(registry, address(this));
        capability = new OpcodeCapability();
    }

    function testArithmeticOpcodesComposeAcrossRegisters() public {
        Instruction[] memory instructions = new Instruction[](9);
        instructions[0] = _load(0, 15);
        instructions[1] = _load(1, 3);
        instructions[2] = _instruction(Opcode.SUB, 0, 1, 2, bytes(""));
        instructions[3] = _instruction(Opcode.MUL, 2, 1, 3, bytes(""));
        instructions[4] = _instruction(Opcode.DIV, 3, 1, 4, bytes(""));
        instructions[5] = _load(5, 12);
        instructions[6] = _instruction(Opcode.ASSERT_EQ, 2, 5, 0, bytes(""));
        instructions[7] = _instruction(Opcode.ASSERT_GTE, 4, 5, 0, bytes(""));
        instructions[8] = _instruction(Opcode.ASSERT_LTE, 4, 5, 0, bytes(""));

        bytes32[16] memory registers = executor.execute(Program({instructions: instructions}));
        assertEq(uint256(registers[2]), 12);
        assertEq(uint256(registers[3]), 36);
        assertEq(uint256(registers[4]), 12);
        assertEq(uint256(registers[6]), 0, "unwritten registers remain zero");
    }

    function testArithmeticUnderflowAndDivisionByZeroRevert() public {
        Instruction[] memory underflow = new Instruction[](3);
        underflow[0] = _load(0, 1);
        underflow[1] = _load(1, 2);
        underflow[2] = _instruction(Opcode.SUB, 0, 1, 2, bytes(""));
        vm.expectRevert(ArithmeticUnderflow.selector);
        executor.execute(Program({instructions: underflow}));

        Instruction[] memory divisionByZero = new Instruction[](3);
        divisionByZero[0] = _load(0, 1);
        divisionByZero[1] = _load(1, 0);
        divisionByZero[2] = _instruction(Opcode.DIV, 0, 1, 2, bytes(""));
        vm.expectRevert(abi.encodeWithSignature("DivisionByZero()"));
        executor.execute(Program({instructions: divisionByZero}));
    }

    function testAdditionAndMultiplicationUseCheckedArithmetic() public {
        Instruction[] memory addition = new Instruction[](3);
        addition[0] = _load(0, type(uint256).max);
        addition[1] = _load(1, 1);
        addition[2] = _instruction(Opcode.ADD, 0, 1, 2, bytes(""));
        vm.expectRevert(stdError.arithmeticError);
        executor.execute(Program({instructions: addition}));

        Instruction[] memory multiplication = new Instruction[](3);
        multiplication[0] = _load(0, type(uint256).max);
        multiplication[1] = _load(1, 2);
        multiplication[2] = _instruction(Opcode.MUL, 0, 1, 2, bytes(""));
        vm.expectRevert(stdError.arithmeticError);
        executor.execute(Program({instructions: multiplication}));
    }

    function testComparisonAssertionErrorsAreDistinct() public {
        Instruction[] memory gte = new Instruction[](3);
        gte[0] = _load(0, 4);
        gte[1] = _load(1, 5);
        gte[2] = _instruction(Opcode.ASSERT_GTE, 0, 1, 0, bytes(""));
        vm.expectRevert(abi.encodeWithSelector(AssertionGteFailed.selector, 4, 5));
        executor.execute(Program({instructions: gte}));

        Instruction[] memory lte = new Instruction[](3);
        lte[0] = _load(0, 6);
        lte[1] = _load(1, 5);
        lte[2] = _instruction(Opcode.ASSERT_LTE, 0, 1, 0, bytes(""));
        vm.expectRevert(abi.encodeWithSelector(AssertionLteFailed.selector, 6, 5));
        executor.execute(Program({instructions: lte}));
    }

    function testBindingsReplaceOnlyTheirSelectedWords() public {
        registry.registerCapability(1, address(capability), capability.sum.selector, CapabilityKind.ACTION);
        DataBinding[] memory bindings = new DataBinding[](2);
        bindings[0] = DataBinding({offset: 0, registerIndex: 0});
        bindings[1] = DataBinding({offset: 32, registerIndex: 1});

        Instruction[] memory instructions = new Instruction[](3);
        instructions[0] = _load(0, 8);
        instructions[1] = _load(1, 13);
        instructions[2] = Instruction({
            opcode: Opcode.EXEC,
            inputA: 0,
            inputB: 0,
            output: 2,
            capability: 1,
            data: abi.encode(abi.encode(bytes32(0), bytes32(0), bytes32(uint256(99))), bindings)
        });

        bytes32[16] memory registers = executor.execute(Program({instructions: instructions}));
        assertEq(uint256(registers[2]), 120);
        assertEq(uint256(capability.lastThirdWord()), 99, "unbound ABI word is preserved");
    }

    function testInvalidBindingPastParamsAndMalformedReturnRevert() public {
        registry.registerCapability(2, address(capability), capability.sum.selector, CapabilityKind.ACTION);
        DataBinding[] memory bindings = new DataBinding[](1);
        bindings[0] = DataBinding({offset: 32, registerIndex: 0});
        Instruction[] memory invalid = new Instruction[](1);
        invalid[0] = Instruction({
            opcode: Opcode.EXEC,
            inputA: 0,
            inputB: 0,
            output: 0,
            capability: 2,
            data: abi.encode(abi.encode(bytes32(0)), bindings)
        });
        vm.expectRevert(abi.encodeWithSelector(InvalidBinding.selector, uint16(32), uint256(32)));
        executor.execute(Program({instructions: invalid}));

        registry.registerCapability(3, address(capability), capability.malformed.selector, CapabilityKind.ACTION);
        Instruction[] memory malformed = new Instruction[](1);
        malformed[0] = Instruction({
            opcode: Opcode.EXEC,
            inputA: 0,
            inputB: 0,
            output: 0,
            capability: 3,
            data: abi.encode(bytes(""), new DataBinding[](0))
        });
        vm.expectRevert(abi.encodeWithSelector(InvalidCapabilityReturn.selector, uint16(3), uint256(96)));
        executor.execute(Program({instructions: malformed}));
    }

    function _load(uint8 output, uint256 value) private pure returns (Instruction memory) {
        return Instruction({
            opcode: Opcode.LOAD_CONST,
            inputA: 0,
            inputB: 0,
            output: output,
            capability: 0,
            data: abi.encode(bytes32(value))
        });
    }

    function _instruction(Opcode opcode, uint8 inputA, uint8 inputB, uint8 output, bytes memory data)
        private
        pure
        returns (Instruction memory)
    {
        return Instruction({opcode: opcode, inputA: inputA, inputB: inputB, output: output, capability: 0, data: data});
    }
}

contract OpcodeCapability {
    bytes32 private _lastThirdWord;

    function sum(bytes calldata params) external returns (bytes32) {
        (bytes32 first, bytes32 second, bytes32 third) = abi.decode(params, (bytes32, bytes32, bytes32));
        _lastThirdWord = third;
        return bytes32(uint256(first) + uint256(second) + uint256(third));
    }

    function lastThirdWord() external view returns (bytes32) {
        return _lastThirdWord;
    }

    function malformed(bytes calldata) external pure returns (bytes memory) {
        return bytes("not a bytes32 return");
    }
}
