import { analyze } from "../sdk/src/Analyzer.ts";
import { FinancialProgram } from "../sdk/src/Program.ts";
import { amount, ratio, token } from "../sdk/src/types.ts";

const WETH = token("WETH", {
  address: "0x0000000000000000000000000000000000000001",
});
const USDC = token("USDC", {
  address: "0x0000000000000000000000000000000000000002",
  decimals: 6,
});
const ACCOUNT = "0x00000000000000000000000000000000000000aa" as const;

function buildLeveragedPosition(): FinancialProgram {
  const program = new FinancialProgram();

  program.aave.supply({
    asset: WETH,
    amount: amount(WETH, 10n * 10n ** 18n),
  });

  const borrowed = program.aave.borrow({
    asset: USDC,
    amount: amount(USDC, 10_000n * 10n ** 6n),
  });

  const wethBefore = program.erc20.balance(WETH, ACCOUNT);
  program.uniswap.exactInputSingle({
    tokenIn: USDC,
    tokenOut: WETH,
    fee: 500,
    amountIn: borrowed,
    minAmountOut: amount(WETH, 28n * 10n ** 17n),
    deadline: 1_900_000_000n,
  });
  const wethAfter = program.erc20.balance(WETH, ACCOUNT);
  const received = program.delta(wethAfter, wethBefore);

  program.assertGte(received, amount(WETH, 28n * 10n ** 17n));
  program.aave.supply({ asset: WETH, amount: received });
  program.assertGte(program.aave.healthFactor(ACCOUNT), ratio(15n * 10n ** 17n));

  return program;
}

function printPolicyPreview(): void {
  const analysis = analyze({ instructions: buildLeveragedPosition().instructions });

  console.log("=== AFVM policy preview ===");
  console.log("Weiroll sequences calls. AFVM sequences typed financial intent and constraints.");
  console.log(`Protocols: ${analysis.protocols.join(", ")}`);
  console.log(`Assets: ${analysis.assets.join(", ")}`);
  console.log(`Actions: ${analysis.actions.join(", ")}`);
  console.log(`Maximum borrow: ${analysis.maxBorrow ?? "none"}`);
  console.log("Postconditions:");
  for (const postcondition of analysis.postconditions) console.log(`  - ${postcondition}`);
}

function printNegativeAuthoringExample(): void {
  try {
    const program = new FinancialProgram();
    program.add(amount(WETH, 1n), amount(USDC, 1n));
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    console.log("\nNegative SDK authoring example (cross-token arithmetic)");
    console.log(`Caught expected SDK error: ${message}`);
  }
}

printPolicyPreview();
printNegativeAuthoringExample();
