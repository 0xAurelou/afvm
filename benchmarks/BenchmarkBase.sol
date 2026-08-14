// SPDX-License-Identifier: MIT

pragma solidity ^0.8.33;

import {Test} from "forge-std/Test.sol";
import {AaveV3Adapter} from "../src/adapters/AaveV3Adapter.sol";
import {IERC20} from "../src/adapters/IERC20.sol";
import {UniswapV3Adapter} from "../src/adapters/UniswapV3Adapter.sol";
import {CapabilityRegistry} from "../src/core/CapabilityRegistry.sol";
import {Executor} from "../src/core/Executor.sol";
import {CapabilityKind, DataBinding, Instruction, Opcode, Program} from "../src/core/Types.sol";
import {MockAaveV3Pool} from "../src/mocks/MockAaveV3Pool.sol";
import {MockERC20} from "../src/mocks/MockERC20.sol";
import {MockUniswapV3Router} from "../src/mocks/MockUniswapV3Router.sol";
import {VM} from "weiroll/VM.sol";

abstract contract BenchmarkBase is Test {
    MockERC20 internal weth;
    MockERC20 internal usdc;
    MockAaveV3Pool internal pool;
    MockUniswapV3Router internal router;

    RawFinancialScenario internal rawScenario;
    WeirollHarness internal weirollHarness;
    WeirollFinancialLibrary internal weirollLibrary;
    AaveV3Adapter internal weirollAave;
    UniswapV3Adapter internal weirollSwap;

    CapabilityRegistry internal registry;
    Executor internal financialVm;
    AaveV3Adapter internal vmAave;
    UniswapV3Adapter internal vmSwap;

    function setUp() public virtual {
        weth = new MockERC20("Wrapped Ether", "WETH", 18);
        usdc = new MockERC20("USD Coin", "USDC", 6);
        pool = new MockAaveV3Pool();
        router = new MockUniswapV3Router(291e24);

        rawScenario = new RawFinancialScenario(weth, usdc, pool, router);

        weirollHarness = new WeirollHarness();
        weirollAave = new AaveV3Adapter(pool, address(weirollHarness));
        weirollSwap = new UniswapV3Adapter(router, address(weirollHarness));
        weirollLibrary = new WeirollFinancialLibrary(weth, usdc, weirollAave, weirollSwap);
        weirollHarness.approveToken(weth, address(weirollAave));
        weirollHarness.approveToken(usdc, address(weirollSwap));

        registry = new CapabilityRegistry(address(this));
        financialVm = new Executor(registry, address(this));
        vmAave = new AaveV3Adapter(pool, address(financialVm));
        vmSwap = new UniswapV3Adapter(router, address(financialVm));
        registry.registerCapability(100, address(vmAave), vmAave.supply.selector, CapabilityKind.ACTION);
        registry.registerCapability(101, address(vmAave), vmAave.borrow.selector, CapabilityKind.ACTION);
        registry.registerCapability(200, address(vmSwap), vmSwap.exactInputSingle.selector, CapabilityKind.ACTION);
        financialVm.approveToken(address(weth), address(vmAave), type(uint256).max);
        financialVm.approveToken(address(usdc), address(vmSwap), type(uint256).max);

        weth.mint(address(rawScenario), 10 ether);
        weth.mint(address(weirollHarness), 10 ether);
        weth.mint(address(financialVm), 10 ether);
        usdc.mint(address(pool), 1_000_000e6);
        weth.mint(address(router), 1_000 ether);
    }

    function _runRaw() internal {
        rawScenario.execute();
        _assertPosition(rawScenario.aave());
    }

    function _runWeiroll() internal {
        bytes32[] memory commands = _weirollCommands();
        weirollHarness.execute(commands, new bytes[](0));
        _assertPosition(weirollAave);
    }

    function _runFinancialVm() internal {
        financialVm.execute(_financialProgram());
        _assertPosition(vmAave);
    }

    function _assertPosition(AaveV3Adapter aave) private view {
        assertEq(pool.collateralOf(address(aave)), 12.91 ether);
        assertEq(pool.debtOf(address(aave)), 10_000e6);
    }

    function _weirollCommands() internal view returns (bytes32[] memory commands) {
        commands = new bytes32[](4);
        commands[0] = _weirollNoArgs(weirollLibrary.supplyInitial.selector, address(weirollLibrary));
        commands[1] = _weirollNoArgs(weirollLibrary.borrow.selector, address(weirollLibrary));
        commands[2] = _weirollNoArgs(weirollLibrary.swap.selector, address(weirollLibrary));
        commands[3] = _weirollNoArgs(weirollLibrary.supplyReceived.selector, address(weirollLibrary));
    }

    function _weirollNoArgs(bytes4 selector, address target) private pure returns (bytes32) {
        uint256 noInputs = uint256(type(uint48).max) << 168;
        uint256 noOutput = uint256(0xff) << 160;
        // flags=0 selects Weiroll DELEGATECALL.
        return bytes32(bytes4(selector)) | bytes32(noInputs | noOutput | uint160(target));
    }

    function _financialProgram() internal view returns (Program memory) {
        Instruction[] memory instructions = new Instruction[](4);
        instructions[0] = _exec(
            100,
            0,
            abi.encode(AaveV3Adapter.SupplyParams({asset: address(weth), amount: 10 ether, onBehalfOf: address(0)})),
            new DataBinding[](0)
        );
        instructions[1] = _exec(
            101,
            1,
            abi.encode(
                AaveV3Adapter.BorrowParams({
                    asset: address(usdc), amount: 10_000e6, interestRateMode: 2, onBehalfOf: address(0)
                })
            ),
            new DataBinding[](0)
        );
        instructions[2] = _exec(
            200,
            2,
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
        DataBinding[] memory amountBinding = new DataBinding[](1);
        amountBinding[0] = DataBinding({offset: 32, registerIndex: 2});
        instructions[3] = _exec(
            100,
            3,
            abi.encode(AaveV3Adapter.SupplyParams({asset: address(weth), amount: 0, onBehalfOf: address(0)})),
            amountBinding
        );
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
}

contract RawFinancialScenario {
    MockERC20 public immutable weth;
    MockERC20 public immutable usdc;
    AaveV3Adapter public immutable aave;
    UniswapV3Adapter public immutable uniswap;

    constructor(MockERC20 weth_, MockERC20 usdc_, MockAaveV3Pool pool, MockUniswapV3Router router) {
        weth = weth_;
        usdc = usdc_;
        aave = new AaveV3Adapter(pool, address(this));
        uniswap = new UniswapV3Adapter(router, address(this));
        weth.approve(address(aave), type(uint256).max);
        usdc.approve(address(uniswap), type(uint256).max);
    }

    function execute() external {
        aave.supply(abi.encode(AaveV3Adapter.SupplyParams(address(weth), 10 ether, address(0))));
        aave.borrow(abi.encode(AaveV3Adapter.BorrowParams(address(usdc), 10_000e6, 2, address(0))));
        uniswap.exactInputSingle(
            abi.encode(UniswapV3Adapter.SwapParams(address(usdc), address(weth), 3_000, 10_000e6, 0, block.timestamp))
        );
        aave.supply(abi.encode(AaveV3Adapter.SupplyParams(address(weth), weth.balanceOf(address(this)), address(0))));
    }
}

contract WeirollHarness is VM {
    function approveToken(IERC20 token, address spender) external {
        token.approve(spender, type(uint256).max);
    }

    function execute(bytes32[] calldata commands, bytes[] memory state) external returns (bytes[] memory) {
        return _execute(commands, state);
    }
}

/// @dev Weiroll delegatecalls this library, so address(this) is the WeirollHarness custody account.
contract WeirollFinancialLibrary {
    MockERC20 public immutable weth;
    MockERC20 public immutable usdc;
    AaveV3Adapter public immutable aave;
    UniswapV3Adapter public immutable uniswap;

    constructor(MockERC20 weth_, MockERC20 usdc_, AaveV3Adapter aave_, UniswapV3Adapter uniswap_) {
        weth = weth_;
        usdc = usdc_;
        aave = aave_;
        uniswap = uniswap_;
    }

    function supplyInitial() external {
        aave.supply(abi.encode(AaveV3Adapter.SupplyParams(address(weth), 10 ether, address(0))));
    }

    function borrow() external {
        aave.borrow(abi.encode(AaveV3Adapter.BorrowParams(address(usdc), 10_000e6, 2, address(0))));
    }

    function swap() external {
        uniswap.exactInputSingle(
            abi.encode(UniswapV3Adapter.SwapParams(address(usdc), address(weth), 3_000, 10_000e6, 0, block.timestamp))
        );
    }

    function supplyReceived() external {
        aave.supply(abi.encode(AaveV3Adapter.SupplyParams(address(weth), weth.balanceOf(address(this)), address(0))));
    }
}
