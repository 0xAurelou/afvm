// SPDX-License-Identifier: MIT

pragma solidity ^0.8.33;

import {Test} from "forge-std/Test.sol";
import {CapabilityRegistry} from "../../src/core/CapabilityRegistry.sol";
import {Executor} from "../../src/core/Executor.sol";
import {CapabilityKind, DataBinding, Instruction, Opcode, Program} from "../../src/core/Types.sol";
import {ArithmeticUnderflow, DivisionByZero} from "../../src/core/Errors.sol";

contract ExecutorFuzzTest is Test {
    CapabilityRegistry internal registry;
    Executor internal executor;
    FuzzCapability internal capability;

    function setUp() public {
        registry = new CapabilityRegistry(address(this));
        executor = new Executor(registry, address(this));
        capability = new FuzzCapability();
        registry.registerCapability(1, address(capability), capability.compose.selector, CapabilityKind.ACTION);
    }

    function testFuzz_ArithmeticProgramComposition(uint128 left, uint128 right) public {
        vm.assume(right != 0);
        vm.assume(left >= right);

        Instruction[] memory instructions = new Instruction[](5);
        instructions[0] = _load(0, left);
        instructions[1] = _load(1, right);
        instructions[2] = _instruction(Opcode.SUB, 0, 1, 2, 0, bytes(""));
        instructions[3] = _instruction(Opcode.ADD, 2, 1, 3, 0, bytes(""));
        instructions[4] = _instruction(Opcode.DIV, 3, 1, 4, 0, bytes(""));

        bytes32[16] memory registers = executor.execute(Program({instructions: instructions}));
        assertEq(uint256(registers[2]), uint256(left) - uint256(right));
        assertEq(uint256(registers[3]), left);
        assertEq(uint256(registers[4]), uint256(left) / uint256(right));
    }

    function testFuzz_RevertWhenSubtractionUnderflows(uint128 smaller, uint128 larger) public {
        vm.assume(smaller < larger);
        Instruction[] memory instructions = new Instruction[](3);
        instructions[0] = _load(0, smaller);
        instructions[1] = _load(1, larger);
        instructions[2] = _instruction(Opcode.SUB, 0, 1, 2, 0, bytes(""));

        vm.expectRevert(ArithmeticUnderflow.selector);
        executor.execute(Program({instructions: instructions}));
    }

    function testFuzz_RevertWhenDividingByZero(uint128 numerator) public {
        Instruction[] memory instructions = new Instruction[](3);
        instructions[0] = _load(0, numerator);
        instructions[1] = _load(1, 0);
        instructions[2] = _instruction(Opcode.DIV, 0, 1, 2, 0, bytes(""));

        vm.expectRevert(DivisionByZero.selector);
        executor.execute(Program({instructions: instructions}));
    }

    function testFuzz_BindingsComposeRegisterValues(uint128 left, uint128 right, uint128 fixedWord) public {
        DataBinding[] memory bindings = new DataBinding[](2);
        bindings[0] = DataBinding({offset: 0, registerIndex: 0});
        bindings[1] = DataBinding({offset: 32, registerIndex: 1});

        Instruction[] memory instructions = new Instruction[](3);
        instructions[0] = _load(0, left);
        instructions[1] = _load(1, right);
        instructions[2] = _instruction(
            Opcode.EXEC,
            0,
            0,
            2,
            1,
            abi.encode(abi.encode(bytes32(0), bytes32(0), bytes32(uint256(fixedWord))), bindings)
        );

        bytes32[16] memory registers = executor.execute(Program({instructions: instructions}));
        assertEq(uint256(registers[2]), uint256(left) + uint256(right) + uint256(fixedWord));
        assertEq(uint256(capability.callCount()), 1);
    }

    function _load(uint8 output, uint256 value) private pure returns (Instruction memory) {
        return _instruction(Opcode.LOAD_CONST, 0, 0, output, 0, abi.encode(bytes32(value)));
    }

    function _instruction(
        Opcode opcode,
        uint8 inputA,
        uint8 inputB,
        uint8 output,
        uint16 capabilityId,
        bytes memory data
    ) private pure returns (Instruction memory) {
        return Instruction({
            opcode: opcode, inputA: inputA, inputB: inputB, output: output, capability: capabilityId, data: data
        });
    }
}

contract FuzzCapability {
    uint256 public callCount;

    function compose(bytes calldata params) external returns (bytes32) {
        ++callCount;
        (bytes32 left, bytes32 right, bytes32 fixedWord) = abi.decode(params, (bytes32, bytes32, bytes32));
        return bytes32(uint256(left) + uint256(right) + uint256(fixedWord));
    }
}
