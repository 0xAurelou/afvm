// SPDX-License-Identifier: MIT

pragma solidity ^0.8.33;

import {Test} from "forge-std/Test.sol";
import {ERC20TransferAdapter} from "../../src/adapters/ERC20TransferAdapter.sol";
import {ERC20BalanceInspector} from "../../src/inspectors/ERC20BalanceInspector.sol";
import {CapabilityRegistry} from "../../src/core/CapabilityRegistry.sol";
import {Executor} from "../../src/core/Executor.sol";
import {CapabilityKind, DataBinding, Instruction, Opcode, Program} from "../../src/core/Types.sol";
import {MockERC20} from "../../src/mocks/MockERC20.sol";

contract ProtocolAdapterFuzzTest is Test {
    CapabilityRegistry internal registry;
    Executor internal executor;
    MockERC20 internal token;
    ERC20TransferAdapter internal transferAdapter;
    ERC20BalanceInspector internal balanceInspector;

    function setUp() public {
        registry = new CapabilityRegistry(address(this));
        executor = new Executor(registry, address(this));
        token = new MockERC20("Mock USD", "mUSD", 6);
        transferAdapter = new ERC20TransferAdapter();
        balanceInspector = new ERC20BalanceInspector();
        registry.registerCapability(
            1, address(transferAdapter), transferAdapter.execute.selector, CapabilityKind.ACTION
        );
        registry.registerCapability(
            2, address(balanceInspector), balanceInspector.inspect.selector, CapabilityKind.INSPECTOR
        );
    }

    function testFuzz_TransferCapabilityMovesExactlyTheBoundAmount(uint96 rawAmount, address recipient) public {
        uint256 amount = bound(uint256(rawAmount), 1, type(uint96).max);
        vm.assume(recipient != address(0));
        vm.assume(recipient != address(executor));

        token.mint(address(executor), amount);
        executor.approveToken(address(token), address(transferAdapter), amount);

        Instruction[] memory instructions = new Instruction[](1);
        instructions[0] = Instruction({
            opcode: Opcode.EXEC,
            inputA: 0,
            inputB: 0,
            output: 0,
            capability: 1,
            data: abi.encode(
                abi.encode(
                    ERC20TransferAdapter.TransferParams({token: address(token), amount: amount, recipient: recipient})
                ),
                new DataBinding[](0)
            )
        });

        bytes32[16] memory registers = executor.execute(Program({instructions: instructions}));
        assertEq(uint256(registers[0]), amount);
        assertEq(token.balanceOf(address(executor)), 0);
        assertEq(token.balanceOf(recipient), amount);
    }

    function testFuzz_InspectorCapabilityReportsExecutorBalance(uint96 rawAmount) public {
        uint256 amount = uint256(rawAmount);
        token.mint(address(executor), amount);

        Instruction[] memory instructions = new Instruction[](1);
        instructions[0] = Instruction({
            opcode: Opcode.INSPECT,
            inputA: 0,
            inputB: 0,
            output: 7,
            capability: 2,
            data: abi.encode(
                abi.encode(ERC20BalanceInspector.BalanceParams({token: address(token), account: address(executor)})),
                new DataBinding[](0)
            )
        });

        bytes32[16] memory registers = executor.execute(Program({instructions: instructions}));
        assertEq(uint256(registers[7]), amount);
        assertEq(uint256(registers[6]), 0, "inspector result cannot bleed into adjacent registers");
    }
}
