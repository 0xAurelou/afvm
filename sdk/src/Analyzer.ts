import { Opcode, formatValue, type IrProgram } from "./types.ts";

export type Analysis = {
  protocols: string[];
  assets: string[];
  actions: string[];
  maxBorrow: string | null;
  recipients: string[];
  postconditions: string[];
};

/** Static, symbolic analysis. It intentionally consumes builder metadata, never opaque calldata. */
export function analyze(program: IrProgram): Analysis {
  const protocols = new Set<string>();
  const assets = new Set<string>();
  const actions = new Set<string>();
  const recipients = new Set<string>();
  const postconditions: string[] = [];
  const borrowTotals = new Map<string, { asset: string; decimals: number; value: bigint }>();
  let hasDynamicBorrow = false;
  for (const instruction of program.instructions) {
    const metadata = instruction.metadata;
    if (!metadata) continue;
    if (metadata.protocol && (instruction.opcode === Opcode.EXEC || metadata.protocol === "Aave V3")) {
      protocols.add(metadata.protocol);
    }
    if (metadata.action && instruction.opcode === Opcode.EXEC) {
      actions.add(metadata.action === "exactInputSingle" ? "swap" : metadata.action);
    }
    for (const [key, value] of Object.entries(metadata.params ?? {})) {
      if (typeof value === "object" && value !== null && "token" in value && typeof value.token === "string") assets.add(value.token);
      if ((key === "asset" || key === "tokenIn" || key === "tokenOut") && typeof value === "string" && !value.startsWith("0x")) assets.add(value);
      if (key === "recipient" && typeof value === "string" && value.startsWith("0x")) recipients.add(value);
    }
    if (metadata.action === "borrow") {
      const asset = metadata.params?.asset;
      const rawAmount = metadata.params?.amount;
      if (typeof asset === "string" && typeof rawAmount === "object" && rawAmount !== null && "literal" in rawAmount && typeof rawAmount.literal === "bigint") {
        const decimals = "decimals" in rawAmount && typeof rawAmount.decimals === "number" ? rawAmount.decimals : 18;
        const address = metadata.params?.assetAddress;
        const key = typeof address === "string" ? address.toLowerCase() : `${asset}:${decimals}`;
        const total = borrowTotals.get(key) ?? { asset, decimals, value: 0n };
        total.value += rawAmount.literal;
        borrowTotals.set(key, total);
      } else hasDynamicBorrow = true;
    }
    if (metadata.assertion) {
      const a = metadata.assertion.left.expression ?? formatValue(metadata.assertion.left);
      const b = metadata.assertion.right.expression ?? formatValue(metadata.assertion.right);
      postconditions.push(`${a} ${metadata.assertion.operator} ${b}`);
    }
  }
  const literalTotals = [...borrowTotals.values()].map(({ asset, decimals, value }) =>
    formatValue({ kind: "amount", token: asset, decimals, value }));
  const maxBorrow = hasDynamicBorrow
    ? literalTotals.length === 0 ? "unknown (register-bound amount)" : `${literalTotals.join(", ")} plus register-bound amount`
    : literalTotals.length === 0 ? null : literalTotals.join(", ");
  return { protocols: [...protocols], assets: [...assets], actions: [...actions], maxBorrow, recipients: [...recipients], postconditions };
}
