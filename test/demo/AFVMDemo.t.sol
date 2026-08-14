// SPDX-License-Identifier: MIT

pragma solidity ^0.8.33;

import {console2} from "forge-std/console2.sol";
import {AssertionGteFailed, CapabilityKindMismatch} from "../../src/core/Errors.sol";
import {DataBinding, Instruction, Opcode, Program} from "../../src/core/Types.sol";
import {AaveV3Adapter} from "../../src/adapters/AaveV3Adapter.sol";
import {UniswapV3Adapter} from "../../src/adapters/UniswapV3Adapter.sol";
import {ERC20BalanceInspector} from "../../src/inspectors/ERC20BalanceInspector.sol";
import {LeveragedPositionTest} from "../integration/LeveragedPosition.t.sol";

/// @notice Presentation-friendly companion demo for the deterministic leveraged-position test.
/// @dev Inherits the integration test so its setUp deploys the same mock protocols and executor.
contract AFVMDemoTest is LeveragedPositionTest {
    function testDemo_successfulLeveragedPosition() public {
        console2.log("=== AFVM demo: successful leveraged position ===");
        console2.log("1. Supply WETH", uint256(10 ether));
        console2.log("2. Borrow USDC", uint256(10_000e6));
        console2.log("3. Swap borrowed USDC for WETH");
        console2.log("4. Measure the WETH balance delta");
        console2.log("5. Resupply the measured WETH delta");

        bytes32[16] memory registers = executor.execute(_demoProgram(2.8 ether, 1.5e18));
        uint256 wethDelta = uint256(registers[2]);
        uint256 healthFactor = uint256(registers[4]);

        console2.log("Measured WETH delta", wethDelta);
        console2.log("Post-execution health factor", healthFactor);
        console2.log("Final WETH wallet balance", weth.balanceOf(address(executor)));
        console2.log("Final WETH collateral", pool.collateralOf(address(aave)));

        assertEq(wethDelta, 5.251852591001476 ether, "measured WETH delta");
        assertEq(healthFactor, 1.5251852591001476e27, "post-execution health factor");
        assertGe(healthFactor, 1.5e18, "minimum health factor");
        assertEq(weth.balanceOf(address(executor)), 0, "resupplied WETH remains in wallet");
        assertEq(pool.collateralOf(address(aave)), 15.251852591001476 ether, "WETH collateral after resupply");
        assertEq(pool.debtOf(address(aave)), 10_000e6, "USDC debt");
    }

    function testDemo_failingHealthFactorRollsBackEverything() public {
        console2.log("=== AFVM demo: failing health factor rolls back ===");
        console2.log("Attempting the same flow with an impossible health factor", uint256(1.6e27));

        vm.expectRevert(
            abi.encodeWithSelector(AssertionGteFailed.selector, uint256(1.5251852591001476e27), uint256(1.6e27))
        );
        executor.execute(_demoProgram(2.8 ether, 1.6e27));

        console2.log("Rollback WETH wallet balance", weth.balanceOf(address(executor)));
        console2.log("Rollback WETH collateral", pool.collateralOf(address(aave)));
        console2.log("Rollback USDC debt", pool.debtOf(address(aave)));
        console2.log("Rollback router USDC balance", usdc.balanceOf(address(router)));

        assertEq(weth.balanceOf(address(executor)), 10 ether, "WETH wallet balance rolled back");
        assertEq(pool.collateralOf(address(aave)), 0, "WETH collateral rolled back");
        assertEq(pool.debtOf(address(aave)), 0, "USDC debt rolled back");
        assertEq(usdc.balanceOf(address(executor)), 0, "borrowed USDC rolled back");
        assertEq(usdc.balanceOf(address(router)), 0, "swap input rolled back");
        assertEq(weth.balanceOf(address(router)), 1_000 ether, "swap output rolled back");
    }

    function testDemo_capabilityFirewallRejectsInspectorAsAction() public {
        console2.log("=== AFVM demo: capability firewall ===");
        Program memory program = _demoProgram(2.8 ether, 1.5e18);
        program.instructions[0].capability = ERC20_BALANCE;

        vm.expectRevert(abi.encodeWithSelector(CapabilityKindMismatch.selector, ERC20_BALANCE, 0, 1));
        executor.execute(program);

        console2.log("Rejected: action attempted through an inspector capability");
        assertEq(weth.balanceOf(address(executor)), 10 ether, "firewall preserves executor state");
    }

    function _demoProgram(uint256 minimumWeth, uint256 minimumHealth) private view returns (Program memory) {
        Instruction[] memory instructions = new Instruction[](12);
        instructions[0] = _demoExec(
            AAVE_SUPPLY,
            5,
            abi.encode(AaveV3Adapter.SupplyParams({asset: address(weth), amount: 10 ether, onBehalfOf: address(0)})),
            new DataBinding[](0)
        );
        instructions[1] = _demoExec(
            AAVE_BORROW,
            6,
            abi.encode(
                AaveV3Adapter.BorrowParams({
                    asset: address(usdc), amount: 10_000e6, interestRateMode: 2, onBehalfOf: address(0)
                })
            ),
            new DataBinding[](0)
        );
        instructions[2] = _demoInspect(
            ERC20_BALANCE,
            0,
            abi.encode(ERC20BalanceInspector.BalanceParams({token: address(weth), account: address(executor)}))
        );
        instructions[3] = _demoExec(
            UNISWAP_SWAP,
            7,
            abi.encode(
                UniswapV3Adapter.SwapParams({
                    tokenIn: address(usdc),
                    tokenOut: address(weth),
                    fee: 3_000,
                    amountIn: 10_000e6,
                    minAmountOut: 0,
                    deadline: block.timestamp
                })
            ),
            new DataBinding[](0)
        );
        instructions[4] = _demoInspect(
            ERC20_BALANCE,
            1,
            abi.encode(ERC20BalanceInspector.BalanceParams({token: address(weth), account: address(executor)}))
        );
        instructions[5] = _demoPrimitive(Opcode.SUB, 1, 0, 2);
        instructions[6] = _demoLoad(3, minimumWeth);
        instructions[7] = _demoPrimitive(Opcode.ASSERT_GTE, 2, 3, 0);

        DataBinding[] memory amountBinding = new DataBinding[](1);
        amountBinding[0] = DataBinding({offset: 32, registerIndex: 2});
        instructions[8] = _demoExec(
            AAVE_SUPPLY,
            8,
            abi.encode(AaveV3Adapter.SupplyParams({asset: address(weth), amount: 0, onBehalfOf: address(0)})),
            amountBinding
        );
        instructions[9] = _demoInspect(AAVE_HEALTH_FACTOR, 4, abi.encode(address(aave)));
        instructions[10] = _demoLoad(9, minimumHealth);
        instructions[11] = _demoPrimitive(Opcode.ASSERT_GTE, 4, 9, 0);
        return Program({instructions: instructions});
    }

    function _demoExec(uint16 capability, uint8 output, bytes memory params, DataBinding[] memory bindings)
        private
        pure
        returns (Instruction memory)
    {
        return Instruction({
            opcode: Opcode.EXEC,
            inputA: 0,
            inputB: 0,
            output: output,
            capability: capability,
            data: abi.encode(params, bindings)
        });
    }

    function _demoInspect(uint16 capability, uint8 output, bytes memory params)
        private
        pure
        returns (Instruction memory)
    {
        return Instruction({
            opcode: Opcode.INSPECT,
            inputA: 0,
            inputB: 0,
            output: output,
            capability: capability,
            data: abi.encode(params, new DataBinding[](0))
        });
    }

    function _demoLoad(uint8 output, uint256 value) private pure returns (Instruction memory) {
        return Instruction({
            opcode: Opcode.LOAD_CONST,
            inputA: 0,
            inputB: 0,
            output: output,
            capability: 0,
            data: abi.encode(bytes32(value))
        });
    }

    function _demoPrimitive(Opcode opcode, uint8 inputA, uint8 inputB, uint8 output)
        private
        pure
        returns (Instruction memory)
    {
        return Instruction({
            opcode: opcode, inputA: inputA, inputB: inputB, output: output, capability: 0, data: bytes("")
        });
    }
}
