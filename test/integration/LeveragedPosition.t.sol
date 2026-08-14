// SPDX-License-Identifier: MIT

pragma solidity ^0.8.33;

import {Test} from "forge-std/Test.sol";
import {AaveV3Adapter} from "../../src/adapters/AaveV3Adapter.sol";
import {UniswapV3Adapter} from "../../src/adapters/UniswapV3Adapter.sol";
import {CapabilityRegistry} from "../../src/core/CapabilityRegistry.sol";
import {Executor} from "../../src/core/Executor.sol";
import {CapabilityKind, DataBinding, Instruction, Opcode, Program} from "../../src/core/Types.sol";
import {AaveV3Inspector} from "../../src/inspectors/AaveV3Inspector.sol";
import {ERC20BalanceInspector} from "../../src/inspectors/ERC20BalanceInspector.sol";
import {MockAaveV3Pool} from "../../src/mocks/MockAaveV3Pool.sol";
import {MockERC20} from "../../src/mocks/MockERC20.sol";
import {MockUniswapV3Router} from "../../src/mocks/MockUniswapV3Router.sol";

contract LeveragedPositionTest is Test {
    uint16 internal constant AAVE_SUPPLY = 100;
    uint16 internal constant AAVE_BORROW = 101;
    uint16 internal constant UNISWAP_SWAP = 200;
    uint16 internal constant ERC20_BALANCE = 10;
    uint16 internal constant AAVE_HEALTH_FACTOR = 110;

    MockERC20 internal weth;
    MockERC20 internal usdc;
    MockAaveV3Pool internal pool;
    MockUniswapV3Router internal router;
    CapabilityRegistry internal registry;
    Executor internal executor;
    AaveV3Adapter internal aave;
    UniswapV3Adapter internal uniswap;
    ERC20BalanceInspector internal balances;
    AaveV3Inspector internal aaveState;

    function setUp() public {
        weth = new MockERC20("Wrapped Ether", "WETH", 18);
        usdc = new MockERC20("USD Coin", "USDC", 6);
        pool = new MockAaveV3Pool();
        pool.setAssetPrice(address(weth), 190_409_000_000);
        pool.setAssetPrice(address(usdc), 1e8);
        // Pinned ETH/USD snapshot: $1,904.09/ETH. 10,000 USDC returns
        // 5.251852591001476 WETH (using the deterministic mock rate).
        router = new MockUniswapV3Router(525185259100147600000000000);
        registry = new CapabilityRegistry(address(this));
        executor = new Executor(registry, address(this));
        aave = new AaveV3Adapter(pool, address(executor));
        uniswap = new UniswapV3Adapter(router, address(executor));
        balances = new ERC20BalanceInspector();
        aaveState = new AaveV3Inspector(pool);

        registry.registerCapability(AAVE_SUPPLY, address(aave), aave.supply.selector, CapabilityKind.ACTION);
        registry.registerCapability(AAVE_BORROW, address(aave), aave.borrow.selector, CapabilityKind.ACTION);
        registry.registerCapability(
            UNISWAP_SWAP, address(uniswap), uniswap.exactInputSingle.selector, CapabilityKind.ACTION
        );
        registry.registerCapability(
            ERC20_BALANCE, address(balances), balances.inspect.selector, CapabilityKind.INSPECTOR
        );
        registry.registerCapability(
            AAVE_HEALTH_FACTOR, address(aaveState), aaveState.healthFactor.selector, CapabilityKind.INSPECTOR
        );

        weth.mint(address(executor), 10 ether);
        usdc.mint(address(pool), 1_000_000e6);
        weth.mint(address(router), 1_000 ether);
        executor.approveToken(address(weth), address(aave), type(uint256).max);
        executor.approveToken(address(usdc), address(uniswap), type(uint256).max);
    }

    function test_completeLeveragedPositionEnforcesDeltasAndHealth() public {
        bytes32[16] memory registers = executor.execute(_leveragedProgram(2.8 ether, 1.5e18));

        assertEq(uint256(registers[2]), 5.251852591001476 ether, "measured WETH delta");
        assertGe(uint256(registers[4]), 1.5e18, "post-execution health factor");
        assertEq(pool.collateralOf(address(aave)), 15.251852591001476 ether);
        assertEq(pool.debtOf(address(aave)), 10_000e6);
        assertEq(weth.balanceOf(address(executor)), 0);
        assertEq(usdc.balanceOf(address(executor)), 0);
    }

    function test_finalHealthAssertionRevertsEveryProtocolEffect() public {
        vm.expectRevert();
        executor.execute(_leveragedProgram(2.8 ether, 2.4e18));

        assertEq(pool.collateralOf(address(aave)), 0);
        assertEq(pool.debtOf(address(aave)), 0);
        assertEq(weth.balanceOf(address(executor)), 10 ether);
        assertEq(usdc.balanceOf(address(executor)), 0);
        assertEq(usdc.balanceOf(address(router)), 0);
    }

    /// @dev Ten financial operations lower to twelve VM instructions because both assertion constants
    ///      occupy registers in the primitive instruction set.
    function _leveragedProgram(uint256 minimumWeth, uint256 minimumHealth) private view returns (Program memory) {
        Instruction[] memory instructions = new Instruction[](12);
        instructions[0] = _exec(
            AAVE_SUPPLY,
            5,
            abi.encode(AaveV3Adapter.SupplyParams({asset: address(weth), amount: 10 ether, onBehalfOf: address(0)})),
            new DataBinding[](0)
        );
        instructions[1] = _exec(
            AAVE_BORROW,
            6,
            abi.encode(
                AaveV3Adapter.BorrowParams({
                    asset: address(usdc), amount: 10_000e6, interestRateMode: 2, onBehalfOf: address(0)
                })
            ),
            new DataBinding[](0)
        );
        instructions[2] = _inspect(
            ERC20_BALANCE,
            0,
            abi.encode(ERC20BalanceInspector.BalanceParams({token: address(weth), account: address(executor)}))
        );
        instructions[3] = _exec(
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
        instructions[4] = _inspect(
            ERC20_BALANCE,
            1,
            abi.encode(ERC20BalanceInspector.BalanceParams({token: address(weth), account: address(executor)}))
        );
        instructions[5] = _primitive(Opcode.SUB, 1, 0, 2);
        instructions[6] = _load(3, minimumWeth);
        instructions[7] = _primitive(Opcode.ASSERT_GTE, 2, 3, 0);

        DataBinding[] memory amountBinding = new DataBinding[](1);
        amountBinding[0] = DataBinding({offset: 32, registerIndex: 2});
        instructions[8] = _exec(
            AAVE_SUPPLY,
            8,
            abi.encode(AaveV3Adapter.SupplyParams({asset: address(weth), amount: 0, onBehalfOf: address(0)})),
            amountBinding
        );
        instructions[9] = _inspect(AAVE_HEALTH_FACTOR, 4, abi.encode(address(aave)));
        instructions[10] = _load(9, minimumHealth);
        instructions[11] = _primitive(Opcode.ASSERT_GTE, 4, 9, 0);
        return Program({instructions: instructions});
    }

    function _exec(uint16 capability, uint8 output, bytes memory params, DataBinding[] memory bindings)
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

    function _inspect(uint16 capability, uint8 output, bytes memory params) private pure returns (Instruction memory) {
        return Instruction({
            opcode: Opcode.INSPECT,
            inputA: 0,
            inputB: 0,
            output: output,
            capability: capability,
            data: abi.encode(params, new DataBinding[](0))
        });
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

    function _primitive(Opcode opcode, uint8 inputA, uint8 inputB, uint8 output)
        private
        pure
        returns (Instruction memory)
    {
        return Instruction({
            opcode: opcode, inputA: inputA, inputB: inputB, output: output, capability: 0, data: bytes("")
        });
    }
}
