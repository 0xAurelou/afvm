// SPDX-License-Identifier: MIT

pragma solidity ^0.8.33;

import {Test} from "forge-std/Test.sol";
import {AaveV3Adapter} from "../../src/adapters/AaveV3Adapter.sol";
import {IAaveV3Pool} from "../../src/adapters/IAaveV3Pool.sol";
import {IUniswapV3Router} from "../../src/adapters/IUniswapV3Router.sol";
import {UniswapV3Adapter} from "../../src/adapters/UniswapV3Adapter.sol";
import {CapabilityRegistry} from "../../src/core/CapabilityRegistry.sol";
import {Executor} from "../../src/core/Executor.sol";
import {CapabilityKind, DataBinding, Instruction, Opcode, Program} from "../../src/core/Types.sol";
import {AaveV3Inspector} from "../../src/inspectors/AaveV3Inspector.sol";
import {ERC20BalanceInspector} from "../../src/inspectors/ERC20BalanceInspector.sol";

/// @notice Optional archive-fork acceptance tests. They skip unless MAINNET_RPC_URL is configured.
contract MainnetForkTest is Test {
    address internal constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address internal constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    IAaveV3Pool internal constant AAVE_POOL = IAaveV3Pool(0x87870Bca3F3fD6335C3F4ce8392D69350B4fA4E2);
    IUniswapV3Router internal constant UNISWAP_ROUTER = IUniswapV3Router(0xE592427A0AEce92De3Edee1F18E0157C05861564);

    uint256 internal constant FORK_BLOCK = 21_000_000;

    function setUp() public {
        string memory rpcUrl = vm.envOr("MAINNET_RPC_URL", string(""));
        if (bytes(rpcUrl).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpcUrl, FORK_BLOCK);
    }

    function testFork_aaveSupplyBorrowAndHealthConstraint() public {
        CapabilityRegistry registry = new CapabilityRegistry(address(this));
        Executor executor = new Executor(registry, address(this));
        AaveV3Adapter adapter = new AaveV3Adapter(AAVE_POOL, address(executor));
        AaveV3Inspector inspector = new AaveV3Inspector(AAVE_POOL);
        registry.registerCapability(100, address(adapter), adapter.supply.selector, CapabilityKind.ACTION);
        registry.registerCapability(101, address(adapter), adapter.borrow.selector, CapabilityKind.ACTION);
        registry.registerCapability(110, address(inspector), inspector.healthFactor.selector, CapabilityKind.INSPECTOR);

        deal(WETH, address(executor), 10 ether);
        executor.approveToken(WETH, address(adapter), type(uint256).max);

        Instruction[] memory instructions = new Instruction[](5);
        instructions[0] = _exec(
            100, 0, abi.encode(AaveV3Adapter.SupplyParams({asset: WETH, amount: 10 ether, onBehalfOf: address(0)}))
        );
        instructions[1] = _exec(
            101,
            1,
            abi.encode(
                AaveV3Adapter.BorrowParams({asset: USDC, amount: 5_000e6, interestRateMode: 2, onBehalfOf: address(0)})
            )
        );
        instructions[2] = _inspect(110, 2, abi.encode(address(adapter)));
        instructions[3] = _load(3, 1.5e18);
        instructions[4] = _primitive(Opcode.ASSERT_GTE, 2, 3, 0);

        bytes32[16] memory registers = executor.execute(Program({instructions: instructions}));
        assertEq(uint256(registers[1]), 5_000e6);
        assertGe(uint256(registers[2]), 1.5e18);
        assertEq(_balanceOf(USDC, address(executor)), 5_000e6);
    }

    function testFork_uniswapBalanceDeltaConstraint() public {
        CapabilityRegistry registry = new CapabilityRegistry(address(this));
        Executor executor = new Executor(registry, address(this));
        UniswapV3Adapter adapter = new UniswapV3Adapter(UNISWAP_ROUTER, address(executor));
        ERC20BalanceInspector inspector = new ERC20BalanceInspector();
        registry.registerCapability(10, address(inspector), inspector.inspect.selector, CapabilityKind.INSPECTOR);
        registry.registerCapability(200, address(adapter), adapter.exactInputSingle.selector, CapabilityKind.ACTION);

        deal(USDC, address(executor), 10_000e6);
        executor.approveToken(USDC, address(adapter), type(uint256).max);

        Instruction[] memory instructions = new Instruction[](6);
        instructions[0] =
            _inspect(10, 0, abi.encode(ERC20BalanceInspector.BalanceParams({token: WETH, account: address(executor)})));
        instructions[1] = _exec(
            200,
            5,
            abi.encode(
                UniswapV3Adapter.SwapParams({
                    tokenIn: USDC,
                    tokenOut: WETH,
                    fee: 500,
                    amountIn: 10_000e6,
                    minAmountOut: 0,
                    deadline: block.timestamp
                })
            )
        );
        instructions[2] =
            _inspect(10, 1, abi.encode(ERC20BalanceInspector.BalanceParams({token: WETH, account: address(executor)})));
        instructions[3] = _primitive(Opcode.SUB, 1, 0, 2);
        instructions[4] = _load(3, 2.8 ether);
        instructions[5] = _primitive(Opcode.ASSERT_GTE, 2, 3, 0);

        bytes32[16] memory registers = executor.execute(Program({instructions: instructions}));
        assertGe(uint256(registers[2]), 2.8 ether);
        assertEq(uint256(registers[2]), _balanceOf(WETH, address(executor)));
    }

    function _exec(uint16 capability, uint8 output, bytes memory params) private pure returns (Instruction memory) {
        return Instruction({
            opcode: Opcode.EXEC,
            inputA: 0,
            inputB: 0,
            output: output,
            capability: capability,
            data: abi.encode(params, new DataBinding[](0))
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

    function _balanceOf(address token, address account) private view returns (uint256 balance) {
        (bool success, bytes memory data) = token.staticcall(abi.encodeWithSignature("balanceOf(address)", account));
        require(success && data.length == 32, "balance query failed");
        balance = abi.decode(data, (uint256));
    }
}
