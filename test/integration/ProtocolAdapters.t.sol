// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {Test} from "forge-std/Test.sol";
import {ERC20TransferAdapter} from "../../src/adapters/ERC20TransferAdapter.sol";
import {AaveV3Adapter} from "../../src/adapters/AaveV3Adapter.sol";
import {UniswapV3Adapter} from "../../src/adapters/UniswapV3Adapter.sol";
import {ERC20BalanceInspector} from "../../src/inspectors/ERC20BalanceInspector.sol";
import {AaveV3Inspector} from "../../src/inspectors/AaveV3Inspector.sol";
import {MockERC20} from "../../src/mocks/MockERC20.sol";
import {MockAaveV3Pool} from "../../src/mocks/MockAaveV3Pool.sol";
import {MockUniswapV3Router} from "../../src/mocks/MockUniswapV3Router.sol";

contract ProtocolAdaptersTest is Test {
    MockERC20 internal weth;
    MockERC20 internal usdc;
    ERC20TransferAdapter internal transferAdapter;
    AaveV3Adapter internal aaveAdapter;
    MockAaveV3Pool internal pool;
    AaveV3Inspector internal aaveInspector;
    UniswapV3Adapter internal swapAdapter;
    MockUniswapV3Router internal router;

    address internal constant RECIPIENT = address(0xBEEF);

    function setUp() public {
        weth = new MockERC20("Wrapped Ether", "WETH", 18);
        usdc = new MockERC20("USD Coin", "USDC", 6);
        transferAdapter = new ERC20TransferAdapter();
        pool = new MockAaveV3Pool();
        aaveAdapter = new AaveV3Adapter(pool, address(this));
        aaveInspector = new AaveV3Inspector(pool);
        router = new MockUniswapV3Router(3e18);
        swapAdapter = new UniswapV3Adapter(router, address(this));

        weth.mint(address(this), 2_000 ether);
        weth.mint(address(pool), 10_000 ether);
        usdc.mint(address(pool), 10_000_000e6);
        weth.mint(address(router), 10_000 ether);
    }

    function test_erc20TransferMovesExactAmount() public {
        uint256 amount = 1_000e6;
        usdc.mint(address(this), amount);
        usdc.approve(address(transferAdapter), amount);

        bytes32 result = transferAdapter.execute(
            abi.encode(
                ERC20TransferAdapter.TransferParams({token: address(usdc), amount: amount, recipient: RECIPIENT})
            )
        );

        assertEq(uint256(result), amount);
        assertEq(usdc.balanceOf(RECIPIENT), amount);
        assertEq(usdc.balanceOf(address(this)), 0);
    }

    function test_aaveSupplyBorrowRepayAndHealthInspection() public {
        uint256 supplied = 1_000 ether;
        weth.approve(address(aaveAdapter), supplied);
        assertEq(
            uint256(aaveAdapter.supply(abi.encode(AaveV3Adapter.SupplyParams(address(weth), supplied, address(0))))),
            supplied
        );
        assertEq(pool.collateralOf(address(aaveAdapter)), supplied);
        assertEq(weth.balanceOf(address(aaveAdapter)), 0);

        uint256 borrowed = 400 ether;
        assertEq(
            uint256(
                aaveAdapter.borrow(
                    abi.encode(AaveV3Adapter.BorrowParams(address(weth), borrowed, 2, address(aaveAdapter)))
                )
            ),
            borrowed
        );
        assertEq(weth.balanceOf(address(this)), 1_400 ether);
        assertEq(uint256(aaveInspector.totalCollateralBase(abi.encode(address(aaveAdapter)))), supplied);
        assertEq(uint256(aaveInspector.totalDebtBase(abi.encode(address(aaveAdapter)))), borrowed);
        assertEq(uint256(aaveInspector.healthFactor(abi.encode(address(aaveAdapter)))), 2.5e18);

        weth.approve(address(aaveAdapter), 250 ether);
        assertEq(
            uint256(aaveAdapter.repay(abi.encode(AaveV3Adapter.RepayParams(address(weth), 250 ether, 2, address(0))))),
            250 ether
        );
        assertEq(pool.debtOf(address(aaveAdapter)), 150 ether);

        // A max-style repayment may exceed the remaining debt; surplus must return to the Executor.
        weth.approve(address(aaveAdapter), 200 ether);
        assertEq(
            uint256(aaveAdapter.repay(abi.encode(AaveV3Adapter.RepayParams(address(weth), 200 ether, 2, address(0))))),
            150 ether
        );
        assertEq(pool.debtOf(address(aaveAdapter)), 0);
        assertEq(weth.balanceOf(address(this)), 1_000 ether);
        assertEq(weth.allowance(address(aaveAdapter), address(pool)), 0);
    }

    function test_swapTransfersOutputToExecutorAndVerifiesDelta() public {
        uint256 amountIn = 100e6;
        usdc.mint(address(this), amountIn);
        usdc.approve(address(swapAdapter), amountIn);

        bytes32 result = swapAdapter.exactInputSingle(
            abi.encode(
                UniswapV3Adapter.SwapParams({
                    tokenIn: address(usdc),
                    tokenOut: address(weth),
                    fee: 3_000,
                    amountIn: amountIn,
                    minAmountOut: 300e6,
                    deadline: block.timestamp
                })
            )
        );

        assertEq(uint256(result), 300e6);
        assertEq(weth.balanceOf(address(this)), 2_000 ether + 300e6);
        assertEq(usdc.balanceOf(address(this)), 0);
    }

    function test_swapMinimumRevertsAtomically() public {
        uint256 amountIn = 100e6;
        usdc.mint(address(this), amountIn);
        usdc.approve(address(swapAdapter), amountIn);
        bytes memory params = abi.encode(
            UniswapV3Adapter.SwapParams({
                tokenIn: address(usdc),
                tokenOut: address(weth),
                fee: 3_000,
                amountIn: amountIn,
                minAmountOut: 300e6 + 1,
                deadline: block.timestamp
            })
        );

        vm.expectRevert();
        swapAdapter.exactInputSingle(params);

        assertEq(usdc.balanceOf(address(this)), amountIn);
        assertEq(usdc.balanceOf(address(swapAdapter)), 0);
        assertEq(weth.balanceOf(address(this)), 2_000 ether);
    }

    function test_erc20InspectorReadsBalance() public {
        ERC20BalanceInspector inspector = new ERC20BalanceInspector();
        usdc.mint(RECIPIENT, 50e6);
        assertEq(
            uint256(inspector.inspect(abi.encode(ERC20BalanceInspector.BalanceParams(address(usdc), RECIPIENT)))), 50e6
        );
    }

    function test_aaveRejectsNonExecutorAndForeignAccount() public {
        bytes memory params = abi.encode(AaveV3Adapter.SupplyParams(address(weth), 1 ether, RECIPIENT));
        vm.expectRevert(abi.encodeWithSelector(AaveV3Adapter.InvalidOnBehalfOf.selector, RECIPIENT));
        aaveAdapter.supply(params);

        vm.prank(RECIPIENT);
        vm.expectRevert(abi.encodeWithSelector(AaveV3Adapter.UnauthorizedExecutor.selector, RECIPIENT));
        aaveAdapter.supply(abi.encode(AaveV3Adapter.SupplyParams(address(weth), 1 ether, address(0))));
    }
}
