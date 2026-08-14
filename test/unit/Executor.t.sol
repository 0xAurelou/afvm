// SPDX-License-Identifier: MIT

pragma solidity ^0.8.33;

import {Test} from "forge-std/Test.sol";
import {CapabilityRegistry} from "../../src/core/CapabilityRegistry.sol";
import {Executor} from "../../src/core/Executor.sol";
import {CapabilityKind, DataBinding, Instruction, Opcode, Program} from "../../src/core/Types.sol";
import {
    AssertionEqualFailed,
    CapabilityCallFailed,
    CapabilityDisabled,
    CapabilityKindMismatch,
    InvalidBinding,
    InvalidRegisterIndex,
    Unauthorized,
    UnknownCapability,
    ZeroSelector
} from "../../src/core/Errors.sol";

contract ExecutorTest is Test {
    CapabilityRegistry internal registry;
    Executor internal executor;
    MockCapability internal mock;

    function setUp() public {
        registry = new CapabilityRegistry(address(this));
        executor = new Executor(registry, address(this));
        mock = new MockCapability();
    }

    function testAcceptanceArithmeticAndAssertion() public {
        Instruction[] memory instructions = new Instruction[](5);
        instructions[0] = _load(0, 10);
        instructions[1] = _load(1, 20);
        instructions[2] = _instruction(Opcode.ADD, 0, 1, 2, 0, bytes(""));
        instructions[3] = _load(3, 30);
        instructions[4] = _instruction(Opcode.ASSERT_EQ, 2, 3, 0, 0, bytes(""));

        bytes32[16] memory registers = executor.execute(Program({instructions: instructions}));
        assertEq(uint256(registers[2]), 30);
    }

    function test_RevertWhenAssertionFails() public {
        Instruction[] memory instructions = new Instruction[](5);
        instructions[0] = _load(0, 10);
        instructions[1] = _load(1, 20);
        instructions[2] = _instruction(Opcode.ADD, 0, 1, 2, 0, bytes(""));
        instructions[3] = _load(3, 40);
        instructions[4] = _instruction(Opcode.ASSERT_EQ, 2, 3, 0, 0, bytes(""));

        vm.expectRevert(
            abi.encodeWithSelector(AssertionEqualFailed.selector, bytes32(uint256(30)), bytes32(uint256(40)))
        );
        executor.execute(Program({instructions: instructions}));
    }

    function testInvalidRegisterAndBindingRevert() public {
        Instruction[] memory invalidRegister = new Instruction[](1);
        invalidRegister[0] = _load(16, 1);
        vm.expectRevert(abi.encodeWithSelector(InvalidRegisterIndex.selector, uint8(16)));
        executor.execute(Program({instructions: invalidRegister}));

        registry.registerCapability(1, address(mock), MockCapability.execute.selector, CapabilityKind.ACTION);
        DataBinding[] memory bindings = new DataBinding[](1);
        bindings[0] = DataBinding({offset: 0, registerIndex: 16});
        Instruction[] memory invalidBindingRegister = new Instruction[](1);
        invalidBindingRegister[0] = _instruction(Opcode.EXEC, 0, 0, 0, 1, abi.encode(abi.encode(bytes32(0)), bindings));
        vm.expectRevert(abi.encodeWithSelector(InvalidRegisterIndex.selector, uint8(16)));
        executor.execute(Program({instructions: invalidBindingRegister}));

        bindings[0] = DataBinding({offset: 1, registerIndex: 0});
        Instruction[] memory invalidBinding = new Instruction[](1);
        invalidBinding[0] = _instruction(Opcode.EXEC, 0, 0, 0, 1, abi.encode(abi.encode(bytes32(0)), bindings));
        vm.expectRevert(abi.encodeWithSelector(InvalidBinding.selector, uint16(1), uint256(32)));
        executor.execute(Program({instructions: invalidBinding}));
    }

    function testUnknownDisabledAndWrongKindCapabilities() public {
        Instruction[] memory instructions = new Instruction[](1);
        instructions[0] = _capabilityInstruction(Opcode.EXEC, 77, bytes(""));
        vm.expectRevert(abi.encodeWithSelector(UnknownCapability.selector, uint16(77)));
        executor.execute(Program({instructions: instructions}));

        registry.registerCapability(2, address(mock), MockCapability.execute.selector, CapabilityKind.ACTION);
        registry.setCapabilityEnabled(2, false);
        instructions[0] = _capabilityInstruction(Opcode.EXEC, 2, abi.encode(bytes(""), new DataBinding[](0)));
        vm.expectRevert(abi.encodeWithSelector(CapabilityDisabled.selector, uint16(2)));
        executor.execute(Program({instructions: instructions}));

        registry.setCapabilityEnabled(2, true);
        instructions[0] = _capabilityInstruction(Opcode.INSPECT, 2, abi.encode(bytes(""), new DataBinding[](0)));
        vm.expectRevert(
            abi.encodeWithSelector(
                CapabilityKindMismatch.selector,
                uint16(2),
                uint8(CapabilityKind.INSPECTOR),
                uint8(CapabilityKind.ACTION)
            )
        );
        executor.execute(Program({instructions: instructions}));
    }

    function testRegistryRejectsInvalidCapabilitiesAndUnknownToggle() public {
        vm.expectRevert(ZeroSelector.selector);
        registry.registerCapability(8, address(mock), bytes4(0), CapabilityKind.ACTION);

        vm.expectRevert(abi.encodeWithSelector(UnknownCapability.selector, uint16(9)));
        registry.setCapabilityEnabled(9, false);
    }

    function testOnlyOwnerCanExecuteCustodiedProgram() public {
        Instruction[] memory instructions = new Instruction[](1);
        instructions[0] = _load(0, 1);

        vm.prank(address(0xBEEF));
        vm.expectRevert(abi.encodeWithSelector(Unauthorized.selector, address(0xBEEF)));
        executor.execute(Program({instructions: instructions}));
    }

    function testActionCallsAndInspectorStaticcalls() public {
        registry.registerCapability(3, address(mock), MockCapability.execute.selector, CapabilityKind.ACTION);
        registry.registerCapability(4, address(mock), MockCapability.inspect.selector, CapabilityKind.INSPECTOR);

        Instruction[] memory action = new Instruction[](1);
        action[0] =
            _capabilityInstruction(Opcode.EXEC, 3, abi.encode(abi.encode(bytes32(uint256(9))), new DataBinding[](0)));
        bytes32[16] memory actionRegisters = executor.execute(Program({instructions: action}));
        assertEq(uint256(actionRegisters[0]), 9);
        assertEq(mock.actionCount(), 1);

        Instruction[] memory inspector = new Instruction[](1);
        inspector[0] = _capabilityInstruction(
            Opcode.INSPECT, 4, abi.encode(abi.encode(bytes32(uint256(11))), new DataBinding[](0))
        );
        bytes32[16] memory inspectRegisters = executor.execute(Program({instructions: inspector}));
        assertEq(uint256(inspectRegisters[0]), 11);

        registry.registerCapability(5, address(mock), MockCapability.execute.selector, CapabilityKind.INSPECTOR);
        inspector[0] = _capabilityInstruction(Opcode.INSPECT, 5, abi.encode(bytes(""), new DataBinding[](0)));
        vm.expectRevert(abi.encodeWithSelector(CapabilityCallFailed.selector, uint16(5)));
        executor.execute(Program({instructions: inspector}));
        assertEq(mock.actionCount(), 1);
    }

    function test_AtomicFailureAndRegisterIsolation() public {
        registry.registerCapability(6, address(mock), MockCapability.execute.selector, CapabilityKind.ACTION);
        DataBinding[] memory bindings = new DataBinding[](1);
        bindings[0] = DataBinding({offset: 0, registerIndex: 0});

        Instruction[] memory failing = new Instruction[](4);
        failing[0] = _load(0, 42);
        failing[1] = _instruction(Opcode.EXEC, 0, 0, 1, 6, abi.encode(abi.encode(bytes32(0)), bindings));
        failing[2] = _load(2, 41);
        failing[3] = _instruction(Opcode.ASSERT_EQ, 1, 2, 0, 0, bytes(""));

        vm.expectRevert(
            abi.encodeWithSelector(AssertionEqualFailed.selector, bytes32(uint256(42)), bytes32(uint256(41)))
        );
        executor.execute(Program({instructions: failing}));
        assertEq(mock.actionCount(), 0, "external action is rolled back with the failed program");

        Instruction[] memory isolated = new Instruction[](2);
        isolated[0] = _load(0, 123);
        isolated[1] = _instruction(Opcode.ADD, 0, 0, 1, 0, bytes(""));
        bytes32[16] memory registers = executor.execute(Program({instructions: isolated}));
        assertEq(uint256(registers[0]), 123);
        assertEq(uint256(registers[1]), 246);
        assertEq(uint256(registers[2]), 0);

        // A separate execution starts from an entirely fresh register file.
        Instruction[] memory fresh = new Instruction[](1);
        fresh[0] = _instruction(Opcode.ADD, 0, 0, 1, 0, bytes(""));
        registers = executor.execute(Program({instructions: fresh}));
        assertEq(uint256(registers[0]), 0);
        assertEq(uint256(registers[1]), 0);
    }

    function _load(uint8 output, uint256 value) internal pure returns (Instruction memory) {
        return _instruction(Opcode.LOAD_CONST, 0, 0, output, 0, abi.encode(bytes32(value)));
    }

    function _capabilityInstruction(Opcode opcode, uint16 capability, bytes memory data)
        internal
        pure
        returns (Instruction memory)
    {
        return _instruction(opcode, 0, 0, 0, capability, data);
    }

    function _instruction(Opcode opcode, uint8 inputA, uint8 inputB, uint8 output, uint16 capability, bytes memory data)
        internal
        pure
        returns (Instruction memory)
    {
        return Instruction({
            opcode: opcode, inputA: inputA, inputB: inputB, output: output, capability: capability, data: data
        });
    }
}

contract MockCapability {
    uint256 public actionCount;

    function execute(bytes calldata params) external returns (bytes32) {
        ++actionCount;
        if (params.length == 0) return bytes32(0);
        return abi.decode(params, (bytes32));
    }

    function inspect(bytes calldata params) external pure returns (bytes32) {
        return abi.decode(params, (bytes32));
    }
}
