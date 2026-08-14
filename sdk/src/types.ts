/** Typed, serialisable intermediate representation for the Financial VM. */

declare const tokenBrand: unique symbol;
declare const amountBrand: unique symbol;
declare const ratioBrand: unique symbol;
declare const balanceBrand: unique symbol;
declare const debtBrand: unique symbol;

export type Address = `0x${string}`;
export type Hex = `0x${string}`;

export type Token<TSymbol extends string = string> = {
  readonly [tokenBrand]: TSymbol;
  readonly symbol: TSymbol;
  readonly address?: Address;
  readonly chainId?: number;
  readonly decimals: number;
};

export type Amount<TToken extends string = string> = {
  readonly [amountBrand]: TToken;
  readonly kind: "amount";
  readonly token: Token<TToken>;
  readonly value: bigint;
};

export type Ratio = {
  readonly [ratioBrand]: true;
  readonly kind: "ratio";
  readonly value: bigint;
};

export type Balance<TToken extends string = string> = {
  readonly [balanceBrand]: TToken;
  readonly kind: "balance";
  readonly token: Token<TToken>;
};

export type Debt<TToken extends string = string> = {
  readonly [debtBrand]: TToken;
  readonly kind: "debt";
  readonly token: Token<TToken>;
};

export type NumericValue = Amount | Ratio | Balance | Debt;
export type ValueKind = NumericValue["kind"];

export function token<TSymbol extends string>(
  symbol: TSymbol,
  options: { address?: Address; chainId?: number; decimals?: number } = {},
): Token<TSymbol> {
  const decimals = options.decimals ?? 18;
  if (!Number.isInteger(decimals) || decimals < 0 || decimals > 255) throw new Error("token decimals must be an integer from 0 to 255");
  if (options.chainId !== undefined && (!Number.isSafeInteger(options.chainId) || options.chainId <= 0)) {
    throw new Error("token chainId must be a positive safe integer");
  }
  return { symbol, address: options.address, chainId: options.chainId, decimals } as Token<TSymbol>;
}

export function amount<TToken extends string>(token_: Token<TToken>, value: bigint): Amount<TToken> {
  if (value < 0n) throw new Error("amount cannot be negative");
  return { kind: "amount", token: token_, value } as Amount<TToken>;
}

export function ratio(value: bigint): Ratio {
  if (value < 0n) throw new Error("ratio cannot be negative");
  return { kind: "ratio", value } as Ratio;
}

export const NATIVE_ETH = token("ETH");

/** `bytes32[16]` register reference. It exists only in the SDK IR. */
export type Register<T extends NumericValue = NumericValue> = {
  readonly id: number;
  readonly type: T;
  readonly label?: string;
};

export const Opcode = {
  EXEC: 0,
  INSPECT: 1,
  LOAD_CONST: 2,
  ADD: 3,
  SUB: 4,
  MUL: 5,
  DIV: 6,
  ASSERT_EQ: 7,
  ASSERT_GTE: 8,
  ASSERT_LTE: 9,
} as const;
export type Opcode = (typeof Opcode)[keyof typeof Opcode];

/** Mirrors Solidity's `Instruction`; `data` is populated by an encoder for external calls. */
export type Instruction = {
  opcode: Opcode;
  inputA: number;
  inputB: number;
  output: number;
  capability: number;
  data: Hex;
};

export type Program = { instructions: Instruction[] };

export type CapabilityKind = "action" | "inspector";
export type Capability = {
  id: number;
  kind: CapabilityKind;
  protocol: string;
  action: string;
  label?: string;
};

export type CapabilityCatalog = ReadonlyMap<number, Capability>;
export type RegisterBinding = { register: number };
export type LiteralBinding = { literal: bigint; token?: string; decimals?: number };
export type Binding = RegisterBinding | LiteralBinding | Address | number | bigint | string | boolean;

/** Human-readable source information retained beside the compact VM instruction. */
export type InstructionMetadata = {
  capabilityKind?: CapabilityKind;
  protocol?: string;
  action?: string;
  params?: Record<string, Binding | undefined>;
  resultType?: ValueDescriptor;
  assertion?: { operator: "=" | ">=" | "<="; left: ValueDescriptor; right: ValueDescriptor };
};

export type ValueDescriptor = {
  kind: ValueKind;
  token?: string;
  tokenAddress?: Address;
  chainId?: number;
  decimals?: number;
  value?: bigint;
  expression?: string;
};

export type IrInstruction = Instruction & { metadata?: InstructionMetadata };
export type IrProgram = { instructions: IrInstruction[] };

export type ParameterEncoder = (instruction: IrInstruction, metadata: InstructionMetadata | undefined) => Hex;

export function descriptor(value: NumericValue): ValueDescriptor {
  if (value.kind === "ratio") return { kind: "ratio", value: value.value };
  if (value.kind === "amount") {
    return {
      kind: "amount", token: value.token.symbol, tokenAddress: value.token.address,
      chainId: value.token.chainId, decimals: value.token.decimals, value: value.value,
    };
  }
  return {
    kind: value.kind, token: value.token.symbol, tokenAddress: value.token.address,
    chainId: value.token.chainId, decimals: value.token.decimals,
  };
}

export function formatValue(value: ValueDescriptor): string {
  if (value.kind === "ratio") return value.value === undefined ? "ratio" : formatUnits(value.value, 18);
  const asset = value.token ?? "value";
  return value.value === undefined ? asset : `${formatUnits(value.value, value.decimals ?? 18)} ${asset}`;
}

export function formatUnits(value: bigint, decimals: number): string {
  const negative = value < 0n;
  const absolute = negative ? -value : value;
  const whole = absolute / 10n ** BigInt(decimals);
  const fraction = (absolute % 10n ** BigInt(decimals)).toString().padStart(decimals, "0").replace(/0+$/, "");
  return `${negative ? "-" : ""}${whole}${fraction ? `.${fraction}` : ""}`;
}
