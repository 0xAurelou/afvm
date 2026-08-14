// SPDX-License-Identifier: MIT

pragma solidity ^0.8.33;

import {StdInvariant} from "forge-std/StdInvariant.sol";
import {Test} from "forge-std/Test.sol";
import {CapabilityRegistry} from "../../src/core/CapabilityRegistry.sol";
import {Executor} from "../../src/core/Executor.sol";
import {CapabilityKind, DataBinding, Instruction, Opcode, Program} from "../../src/core/Types.sol";

contract ExecutorInvariantTest is StdInvariant, Test {
    ExecutorInvariantHandler internal handler;

    function setUp() public {
        handler = new ExecutorInvariantHandler();
        targetContract(address(handler));
    }

    function invariant_successfulActionsMatchTheModel() public view {
        assertEq(handler.capability().actionCount(), handler.expectedActions());
    }

    function invariant_failedPostconditionsAreAtomic() public view {
        assertTrue(handler.atomicityHeld());
    }

    function invariant_registeredSelectorCannotReachAnotherAction() public view {
        assertEq(handler.capability().unregisteredActionCount(), 0);
    }

    function invariant_executorLeavesNoExecutionState() public view {
        // Registry and owner are immutable, so slot zero is Executor._entered.
        assertEq(uint256(vm.load(address(handler.executor()), bytes32(0))), 0);
    }
}

contract ExecutorInvariantHandler {
    CapabilityRegistry public immutable registry;
    Executor public immutable executor;
    InvariantCapability public immutable capability;

    uint256 public expectedActions;
    bool public atomicityHeld = true;

    constructor() {
        registry = new CapabilityRegistry(address(this));
        executor = new Executor(registry, address(this));
        capability = new InvariantCapability();
        registry.registerCapability(1, address(capability), capability.action.selector, CapabilityKind.ACTION);
    }

    function executeSuccessfulAction(uint96 value) external {
        Instruction[] memory instructions = new Instruction[](1);
        instructions[0] = _action(1, value);
        executor.execute(Program({instructions: instructions}));
        ++expectedActions;
    }

    function executeFailingPostcondition(uint96 value) external {
        uint256 countBefore = capability.actionCount();
        Instruction[] memory instructions = new Instruction[](3);
        instructions[0] = _action(1, value);
        instructions[1] = Instruction({
            opcode: Opcode.LOAD_CONST,
            inputA: 0,
            inputB: 0,
            output: 1,
            capability: 0,
            data: abi.encode(bytes32(uint256(value) + 1))
        });
        instructions[2] =
            Instruction({opcode: Opcode.ASSERT_EQ, inputA: 0, inputB: 1, output: 0, capability: 0, data: bytes("")});

        (bool success,) =
            address(executor).call(abi.encodeCall(Executor.execute, (Program({instructions: instructions}))));
        if (success || capability.actionCount() != countBefore) atomicityHeld = false;
    }

    function attemptUnknownCapability(uint16 capabilityId, uint96 value) external {
        if (capabilityId == 1) return;
        uint256 countBefore = capability.actionCount();
        Instruction[] memory instructions = new Instruction[](1);
        instructions[0] = _action(capabilityId, value);
        (bool success,) =
            address(executor).call(abi.encodeCall(Executor.execute, (Program({instructions: instructions}))));
        if (success || capability.actionCount() != countBefore) atomicityHeld = false;
    }

    function _action(uint16 capabilityId, uint96 value) private pure returns (Instruction memory) {
        return Instruction({
            opcode: Opcode.EXEC,
            inputA: 0,
            inputB: 0,
            output: 0,
            capability: capabilityId,
            data: abi.encode(abi.encode(bytes32(uint256(value))), new DataBinding[](0))
        });
    }
}

contract InvariantCapability {
    uint256 public actionCount;
    uint256 public unregisteredActionCount;

    function action(bytes calldata params) external returns (bytes32) {
        ++actionCount;
        return abi.decode(params, (bytes32));
    }

    function unregisteredAction(bytes calldata params) external returns (bytes32) {
        ++unregisteredActionCount;
        return abi.decode(params, (bytes32));
    }
}
