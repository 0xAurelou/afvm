import type { Address, Amount, Balance, Register } from "./types.ts";
import type { FinancialProgram, ValueInput } from "./Program.ts";

/** Contract shape for protocol-specific balance-sheet readers. */
export interface IBalanceSheetInspector {
  totalAssets(account: Address): Promise<bigint>;
  totalLiabilities(account: Address): Promise<bigint>;
  nav(account: Address): Promise<bigint>;
  grossExposure(account: Address): Promise<bigint>;
}

export function assertNavDeltaGte(
  program: FinancialProgram,
  before: Register<Balance<"NAV">>,
  after: Register<Balance<"NAV">>,
  minimum: ValueInput<Amount<"NAV">>,
): void {
  program.balanceSheet.assertNavDeltaGte(before, after, minimum);
}
