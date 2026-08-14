// SPDX-License-Identifier: MIT

pragma solidity ^0.8.33;

import {Test} from "forge-std/Test.sol";
import {AaveV3Adapter} from "../../src/adapters/AaveV3Adapter.sol";
import {UniswapV3Adapter} from "../../src/adapters/UniswapV3Adapter.sol";
import {MockERC20} from "../../src/mocks/MockERC20.sol";
import {MockAaveV3Pool} from "../../src/mocks/MockAaveV3Pool.sol";
import {MockUniswapV3Router} from "../../src/mocks/MockUniswapV3Router.sol";

contract FinancialAdaptersFuzzTest is Test {
    uint256 private constant MAX_AMOUNT = 1e24;
    uint256 private constant RATE_X18 = 3e18;

    MockERC20 internal weth;
    MockERC20 internal usdc;
    MockAaveV3Pool internal pool;
    AaveV3Adapter internal aave;
    MockUniswapV3Router internal router;
    UniswapV3Adapter internal uniswap;

    function setUp() public {
        weth = new MockERC20("Wrapped Ether", "WETH", 18);
        usdc = new MockERC20("USD Coin", "USDC", 6);
        pool = new MockAaveV3Pool();
        aave = new AaveV3Adapter(pool, address(this));
        router = new MockUniswapV3Router(RATE_X18);
        uniswap = new UniswapV3Adapter(router, address(this));
    }

    function testFuzz_AaveSupplyBorrowRepayMaintainsAccountingAndCleanup(
        uint96 suppliedRaw,
        uint96 borrowedRaw,
        uint96 repaidRaw,
        uint32 interestRateMode
    ) public {
        uint256 supplied = bound(uint256(suppliedRaw), 1, MAX_AMOUNT);
        uint256 borrowed = bound(uint256(borrowedRaw), 1, MAX_AMOUNT);
        uint256 requestedRepayment = bound(uint256(repaidRaw), 0, MAX_AMOUNT);
        uint256 actualRepayment = requestedRepayment > borrowed ? borrowed : requestedRepayment;

        // The test account has enough to supply and can deliberately over-request a repayment.
        weth.mint(address(this), supplied + requestedRepayment);
        weth.mint(address(pool), MAX_AMOUNT);

        weth.approve(address(aave), supplied);
        bytes32 suppliedResult = aave.supply(
            abi.encode(AaveV3Adapter.SupplyParams({asset: address(weth), amount: supplied, onBehalfOf: address(0)}))
        );
        assertEq(uint256(suppliedResult), supplied);
        assertEq(pool.collateralOf(address(aave)), supplied);
        assertEq(weth.balanceOf(address(aave)), 0);
        assertEq(weth.allowance(address(aave), address(pool)), 0, "supply clears the pool allowance");

        bytes32 borrowedResult = aave.borrow(
            abi.encode(
                AaveV3Adapter.BorrowParams({
                    asset: address(weth),
                    amount: borrowed,
                    interestRateMode: interestRateMode,
                    onBehalfOf: address(aave)
                })
            )
        );
        assertEq(uint256(borrowedResult), borrowed);
        assertEq(pool.debtOf(address(aave)), borrowed);
        assertEq(weth.balanceOf(address(aave)), 0, "borrowed asset returns to the executor");

        // The executor has its unused repayment reserve plus the borrowed asset.
        assertEq(weth.balanceOf(address(this)), requestedRepayment + borrowed);
        weth.approve(address(aave), requestedRepayment);
        bytes32 repaidResult = aave.repay(
            abi.encode(
                AaveV3Adapter.RepayParams({
                    asset: address(weth),
                    amount: requestedRepayment,
                    interestRateMode: interestRateMode,
                    onBehalfOf: address(0)
                })
            )
        );

        assertEq(uint256(repaidResult), actualRepayment);
        assertEq(pool.debtOf(address(aave)), borrowed - actualRepayment);
        assertEq(pool.collateralOf(address(aave)), supplied);
        assertEq(weth.balanceOf(address(aave)), 0, "repayment surplus does not remain in the adapter");
        assertEq(weth.balanceOf(address(this)), requestedRepayment + borrowed - actualRepayment);
        assertEq(weth.allowance(address(aave), address(pool)), 0, "repay clears the pool allowance");
    }

    function testFuzz_UniswapExactInputHonorsMinimumAndConservesBalances(
        uint96 amountInRaw,
        uint96 minimumRaw,
        uint24 fee
    ) public {
        uint256 amountIn = bound(uint256(amountInRaw), 1, MAX_AMOUNT);
        uint256 amountOut = amountIn * 3;
        uint256 minimum = bound(uint256(minimumRaw), 0, amountOut);
        usdc.mint(address(this), amountIn);
        weth.mint(address(router), amountOut);
        usdc.approve(address(uniswap), amountIn);

        bytes32 result = uniswap.exactInputSingle(
            abi.encode(
                UniswapV3Adapter.SwapParams({
                    tokenIn: address(usdc),
                    tokenOut: address(weth),
                    fee: fee,
                    amountIn: amountIn,
                    minAmountOut: minimum,
                    deadline: block.timestamp
                })
            )
        );

        assertEq(uint256(result), amountOut);
        assertEq(usdc.balanceOf(address(this)), 0);
        assertEq(usdc.balanceOf(address(uniswap)), 0, "input cannot become stranded in adapter");
        assertEq(usdc.balanceOf(address(router)), amountIn);
        assertEq(weth.balanceOf(address(this)), amountOut);
        assertEq(usdc.allowance(address(uniswap), address(router)), 0, "swap clears the router allowance");
    }

    function testFuzz_UniswapMinimumFailureRollsBackInputAndAllowance(uint96 amountInRaw, uint24 fee) public {
        uint256 amountIn = bound(uint256(amountInRaw), 1, MAX_AMOUNT);
        uint256 amountOut = amountIn * 3;
        usdc.mint(address(this), amountIn);
        weth.mint(address(router), amountOut);
        usdc.approve(address(uniswap), amountIn);

        bytes memory params = abi.encode(
            UniswapV3Adapter.SwapParams({
                tokenIn: address(usdc),
                tokenOut: address(weth),
                fee: fee,
                amountIn: amountIn,
                minAmountOut: amountOut + 1,
                deadline: block.timestamp
            })
        );
        vm.expectRevert(
            abi.encodeWithSelector(MockUniswapV3Router.TooLittleReceived.selector, amountOut + 1, amountOut)
        );
        uniswap.exactInputSingle(params);

        assertEq(usdc.balanceOf(address(this)), amountIn);
        assertEq(usdc.balanceOf(address(uniswap)), 0);
        assertEq(usdc.balanceOf(address(router)), 0);
        assertEq(weth.balanceOf(address(this)), 0);
        assertEq(usdc.allowance(address(this), address(uniswap)), amountIn, "failed transferFrom is rolled back");
        assertEq(usdc.allowance(address(uniswap), address(router)), 0, "failed approval is rolled back");
    }
}
