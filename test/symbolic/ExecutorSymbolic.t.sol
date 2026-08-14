// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {CapabilityRegistry} from "../../src/core/CapabilityRegistry.sol";
import {Executor} from "../../src/core/Executor.sol";
import {CapabilityKind, DataBinding, Instruction, Opcode, Program} from "../../src/core/Types.sol";

/// @notice Bounded symbolic obligations for the interpreter's primitive instruction semantics.
/// @dev Halmos discovers `check_` functions and treats their scalar parameters as symbolic values.
contract ExecutorSymbolicTest {
    CapabilityRegistry internal registry;
    Executor internal executor;
    SymbolicCapability internal capability;
    SymbolicInspector internal inspector;

    function setUp() public {
        registry = new CapabilityRegistry(address(this));
        executor = new Executor(registry, address(this));
        capability = new SymbolicCapability();
        inspector = new SymbolicInspector();
        registry.registerCapability(1, address(capability), SymbolicCapability.execute.selector, CapabilityKind.ACTION);
        registry.registerCapability(2, address(inspector), SymbolicInspector.inspect.selector, CapabilityKind.INSPECTOR);
    }

    function check_loadConstPreservesWord(bytes32 value) public {
        Instruction[] memory instructions = new Instruction[](1);
        instructions[0] = _load(7, value);

        bytes32[16] memory registers = executor.execute(Program({instructions: instructions}));
        assert(registers[7] == value);
        assert(registers[6] == bytes32(0));
        assert(registers[8] == bytes32(0));
    }

    /// @dev uint128 operands make overflow unreachable, isolating ADD semantics from Solidity panic behavior.
    function check_addForNonOverflowDomain(uint128 left, uint128 right) public {
        bytes32[16] memory registers = executor.execute(_binaryProgram(Opcode.ADD, left, right));
        assert(uint256(registers[2]) == uint256(left) + uint256(right));
        assert(registers[0] == bytes32(uint256(left)));
        assert(registers[1] == bytes32(uint256(right)));
        assert(registers[3] == bytes32(0));
    }

    function check_addOverflowReverts(uint256 nonzero) public {
        if (nonzero == 0) return;
        (bool success,) = address(executor)
            .call(abi.encodeCall(Executor.execute, (_binaryProgram(Opcode.ADD, type(uint256).max, nonzero))));
        assert(!success);
    }

    /// @dev uint64 operands make multiplication overflow unreachable.
    function check_mulForNonOverflowDomain(uint64 left, uint64 right) public {
        bytes32[16] memory registers = executor.execute(_binaryProgram(Opcode.MUL, left, right));
        assert(uint256(registers[2]) == uint256(left) * uint256(right));
        assert(registers[0] == bytes32(uint256(left)));
        assert(registers[1] == bytes32(uint256(right)));
    }

    function check_mulOverflowReverts(uint256 value) public {
        if (value <= type(uint256).max / 2) return;
        (bool success,) =
            address(executor).call(abi.encodeCall(Executor.execute, (_binaryProgram(Opcode.MUL, value, 2))));
        assert(!success);
    }

    function check_subForOrderedDomain(uint128 left, uint128 right) public {
        if (left < right) return;
        bytes32[16] memory registers = executor.execute(_binaryProgram(Opcode.SUB, left, right));
        assert(uint256(registers[2]) == uint256(left) - uint256(right));
    }

    function check_subUnderflowReverts(uint128 right) public {
        if (right == 0) return;
        (bool success,) =
            address(executor).call(abi.encodeCall(Executor.execute, (_binaryProgram(Opcode.SUB, 0, right))));
        assert(!success);
    }

    function check_divForNonZeroDomain(uint128 numerator, uint128 divisor) public {
        if (divisor == 0) return;
        bytes32[16] memory registers = executor.execute(_binaryProgram(Opcode.DIV, numerator, divisor));
        assert(uint256(registers[2]) == uint256(numerator) / uint256(divisor));
    }

    function check_divisionByZeroReverts(uint128 numerator) public {
        (bool success,) =
            address(executor).call(abi.encodeCall(Executor.execute, (_binaryProgram(Opcode.DIV, numerator, 0))));
        assert(!success);
    }

    function check_assertionsAcceptEqualOrderedValues(uint128 lower, uint128 delta) public {
        uint256 upper = uint256(lower) + uint256(delta);
        Instruction[] memory instructions = new Instruction[](5);
        instructions[0] = _load(0, bytes32(uint256(lower)));
        instructions[1] = _load(1, bytes32(upper));
        instructions[2] = _instruction(Opcode.ASSERT_EQ, 0, 0, 0, 0, bytes(""));
        instructions[3] = _instruction(Opcode.ASSERT_GTE, 1, 0, 0, 0, bytes(""));
        instructions[4] = _instruction(Opcode.ASSERT_LTE, 0, 1, 0, 0, bytes(""));

        bytes32[16] memory registers = executor.execute(Program({instructions: instructions}));
        assert(registers[0] == bytes32(uint256(lower)));
        assert(registers[1] == bytes32(upper));
    }

    function check_assertEqMismatchReverts(uint128 left, uint128 right) public {
        if (left == right) return;
        Instruction[] memory instructions = new Instruction[](3);
        instructions[0] = _load(0, bytes32(uint256(left)));
        instructions[1] = _load(1, bytes32(uint256(right)));
        instructions[2] = _instruction(Opcode.ASSERT_EQ, 0, 1, 0, 0, bytes(""));

        (bool success,) =
            address(executor).call(abi.encodeCall(Executor.execute, (Program({instructions: instructions}))));
        assert(!success);
    }

    function check_assertGteMismatchReverts(uint128 smaller, uint128 larger) public {
        if (smaller >= larger) return;
        assert(!_assertionSucceeds(Opcode.ASSERT_GTE, smaller, larger));
    }

    function check_assertLteMismatchReverts(uint128 smaller, uint128 larger) public {
        if (smaller >= larger) return;
        assert(!_assertionSucceeds(Opcode.ASSERT_LTE, larger, smaller));
    }

    /// @notice A short composition confirms intermediate values and untouched registers remain isolated.
    function check_shortCompositionAndRegisterIsolation(uint32 first, uint32 second, uint32 factor) public {
        Instruction[] memory instructions = new Instruction[](5);
        instructions[0] = _load(0, bytes32(uint256(first)));
        instructions[1] = _load(1, bytes32(uint256(second)));
        instructions[2] = _instruction(Opcode.ADD, 0, 1, 2, 0, bytes(""));
        instructions[3] = _load(3, bytes32(uint256(factor)));
        instructions[4] = _instruction(Opcode.MUL, 2, 3, 4, 0, bytes(""));

        bytes32[16] memory registers = executor.execute(Program({instructions: instructions}));
        assert(uint256(registers[2]) == uint256(first) + uint256(second));
        assert(uint256(registers[4]) == (uint256(first) + uint256(second)) * uint256(factor));
        assert(registers[5] == bytes32(0));
        assert(registers[15] == bytes32(0));
    }

    /// @notice Every execution starts with a fresh zeroed register file.
    function check_registersDoNotLeakAcrossExecutions(bytes32 value) public {
        Instruction[] memory firstInstructions = new Instruction[](1);
        firstInstructions[0] = _load(0, value);
        bytes32[16] memory first = executor.execute(Program({instructions: firstInstructions}));
        assert(first[0] == value);

        Instruction[] memory secondInstructions = new Instruction[](1);
        secondInstructions[0] = _instruction(Opcode.ADD, 0, 0, 1, 0, bytes(""));
        bytes32[16] memory second = executor.execute(Program({instructions: secondInstructions}));
        assert(second[0] == bytes32(0));
        assert(second[1] == bytes32(0));
    }

    function check_unknownCapabilityCannotReachRegisteredAction(uint16 unknownId, bytes32 value) public {
        if (unknownId == 1) return;
        Instruction[] memory instructions = new Instruction[](1);
        instructions[0] =
            _capabilityInstruction(Opcode.EXEC, unknownId, abi.encode(abi.encode(value), new DataBinding[](0)));

        (bool success,) =
            address(executor).call(abi.encodeCall(Executor.execute, (Program({instructions: instructions}))));
        assert(!success);
        assert(capability.callCount() == 0);
    }

    function check_disabledCapabilityCannotReachRegisteredAction(bytes32 value) public {
        registry.setCapabilityEnabled(1, false);
        Instruction[] memory instructions = new Instruction[](1);
        instructions[0] = _capabilityInstruction(Opcode.EXEC, 1, abi.encode(abi.encode(value), new DataBinding[](0)));

        (bool success,) =
            address(executor).call(abi.encodeCall(Executor.execute, (Program({instructions: instructions}))));
        assert(!success);
        assert(capability.callCount() == 0);
    }

    function check_inspectorCapabilityCannotExecuteAction(bytes32 value) public {
        Instruction[] memory instructions = new Instruction[](1);
        instructions[0] = _capabilityInstruction(Opcode.EXEC, 2, abi.encode(abi.encode(value), new DataBinding[](0)));

        (bool success,) =
            address(executor).call(abi.encodeCall(Executor.execute, (Program({instructions: instructions}))));
        assert(!success);
        assert(capability.callCount() == 0);
    }

    function check_actionCapabilityCannotBeInspected(bytes32 value) public {
        Instruction[] memory instructions = new Instruction[](1);
        instructions[0] = _capabilityInstruction(Opcode.INSPECT, 1, abi.encode(abi.encode(value), new DataBinding[](0)));

        (bool success,) =
            address(executor).call(abi.encodeCall(Executor.execute, (Program({instructions: instructions}))));
        assert(!success);
        assert(capability.callCount() == 0);
    }

    function check_nonOwnerCannotExecute(bytes32 value) public {
        SymbolicCaller caller = new SymbolicCaller();
        Instruction[] memory instructions = new Instruction[](1);
        instructions[0] = _load(0, value);

        bool success = caller.tryExecute(executor, Program({instructions: instructions}));
        assert(!success);
    }

    function check_successfulExecReturnsCapabilityResult(bytes32 value) public {
        Instruction[] memory instructions = new Instruction[](1);
        instructions[0] = _capabilityInstruction(Opcode.EXEC, 1, abi.encode(abi.encode(value), new DataBinding[](0)));

        bytes32[16] memory registers = executor.execute(Program({instructions: instructions}));
        assert(registers[0] == value);
        assert(capability.callCount() == 1);
    }

    function check_successfulInspectReturnsInspectorResult(bytes32 value) public {
        Instruction[] memory instructions = new Instruction[](1);
        instructions[0] = _capabilityInstruction(Opcode.INSPECT, 2, abi.encode(abi.encode(value), new DataBinding[](0)));

        bytes32[16] memory registers = executor.execute(Program({instructions: instructions}));
        assert(registers[0] == value);
    }

    /// @notice An ABI-word binding replaces adapter params with the selected register value.
    function check_dataBindingSubstitutesRegisterValue(bytes32 value) public {
        DataBinding[] memory bindings = new DataBinding[](1);
        bindings[0] = DataBinding({offset: 0, registerIndex: 0});

        Instruction[] memory instructions = new Instruction[](2);
        instructions[0] = _load(0, value);
        instructions[1] = _instruction(Opcode.EXEC, 0, 0, 1, 1, abi.encode(abi.encode(bytes32(0)), bindings));

        bytes32[16] memory registers = executor.execute(Program({instructions: instructions}));
        assert(registers[0] == value);
        assert(registers[1] == value);
        assert(capability.callCount() == 1);
    }

    function test_symbolicHarnessSmoke() public {
        Instruction[] memory instructions = new Instruction[](1);
        instructions[0] = _capabilityInstruction(
            Opcode.INSPECT, 2, abi.encode(abi.encode(bytes32(uint256(7))), new DataBinding[](0))
        );
        bytes32[16] memory registers = executor.execute(Program({instructions: instructions}));
        require(registers[0] == bytes32(uint256(7)), "symbolic smoke failed");
    }

    /// @notice Failure after an action rolls back the adapter's persistent mutation.
    function check_failedPostconditionIsAtomic(bytes32 value) public {
        Instruction[] memory instructions = new Instruction[](3);
        instructions[0] = _capabilityInstruction(Opcode.EXEC, 1, abi.encode(abi.encode(value), new DataBinding[](0)));
        instructions[1] = _load(1, value == bytes32(0) ? bytes32(uint256(1)) : bytes32(0));
        instructions[2] = _instruction(Opcode.ASSERT_EQ, 0, 1, 0, 0, bytes(""));

        (bool success,) =
            address(executor).call(abi.encodeCall(Executor.execute, (Program({instructions: instructions}))));
        assert(!success);
        assert(capability.callCount() == 0);
    }

    function _binaryProgram(Opcode opcode, uint256 left, uint256 right) private pure returns (Program memory program) {
        Instruction[] memory instructions = new Instruction[](3);
        instructions[0] = _load(0, bytes32(left));
        instructions[1] = _load(1, bytes32(right));
        instructions[2] = _instruction(opcode, 0, 1, 2, 0, bytes(""));
        return Program({instructions: instructions});
    }

    function _assertionSucceeds(Opcode opcode, uint256 left, uint256 right) private returns (bool success) {
        (success,) = address(executor).call(abi.encodeCall(Executor.execute, (_binaryProgram(opcode, left, right))));
    }

    function _load(uint8 output, bytes32 value) private pure returns (Instruction memory) {
        return _instruction(Opcode.LOAD_CONST, 0, 0, output, 0, abi.encode(value));
    }

    function _capabilityInstruction(Opcode opcode, uint16 capabilityId, bytes memory data)
        private
        pure
        returns (Instruction memory)
    {
        return _instruction(opcode, 0, 0, 0, capabilityId, data);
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

contract SymbolicCapability {
    uint256 public callCount;

    function execute(bytes calldata params) external returns (bytes32) {
        ++callCount;
        return abi.decode(params, (bytes32));
    }
}

contract SymbolicInspector {
    function inspect(bytes calldata params) external pure returns (bytes32) {
        return abi.decode(params, (bytes32));
    }
}

contract SymbolicCaller {
    function tryExecute(Executor executor, Program calldata program) external returns (bool success) {
        (success,) = address(executor).call(abi.encodeCall(Executor.execute, (program)));
    }
}
