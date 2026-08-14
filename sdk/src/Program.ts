import { REGISTER_COUNT, UNUSED_REGISTER, register } from "./Register.ts";
import {
  amount, descriptor, NATIVE_ETH, Opcode, ratio, token, type Address, type Amount, type Balance,
  type Binding, type Capability, type CapabilityCatalog, type Debt, type InstructionMetadata,
  type IrInstruction, type IrProgram, type NumericValue, type Ratio, type Register, type Token,
  type ValueDescriptor,
} from "./types.ts";

export const DEFAULT_CAPABILITIES: Capability[] = [
  { id: 1, kind: "action", protocol: "ERC20", action: "transfer", label: "ERC20_TRANSFER" },
  { id: 10, kind: "inspector", protocol: "ERC20", action: "balance", label: "ERC20_BALANCE" },
  { id: 11, kind: "inspector", protocol: "ETH", action: "balance", label: "ETH_BALANCE" },
  { id: 100, kind: "action", protocol: "Aave V3", action: "supply", label: "AAVE_SUPPLY" },
  { id: 101, kind: "action", protocol: "Aave V3", action: "borrow", label: "AAVE_BORROW" },
  { id: 102, kind: "action", protocol: "Aave V3", action: "repay", label: "AAVE_REPAY" },
  { id: 110, kind: "inspector", protocol: "Aave V3", action: "healthFactor", label: "AAVE_HEALTH_FACTOR" },
  { id: 111, kind: "inspector", protocol: "Aave V3", action: "totalCollateralBase", label: "AAVE_TOTAL_COLLATERAL_BASE" },
  { id: 112, kind: "inspector", protocol: "Aave V3", action: "totalDebtBase", label: "AAVE_TOTAL_DEBT_BASE" },
  { id: 113, kind: "inspector", protocol: "Aave V3", action: "availableBorrowsBase", label: "AAVE_AVAILABLE_BORROWS_BASE" },
  { id: 200, kind: "action", protocol: "Uniswap V3", action: "exactInputSingle", label: "UNISWAP_EXACT_INPUT_SINGLE" },
];

export type ProgramOptions = { capabilities?: Iterable<Capability> };
export type ValueInput<T extends NumericValue> = T | Register<T>;

type Entry = { ref: Register; assigned: boolean };

function isRegister<T extends NumericValue>(value: ValueInput<T>): value is Register<T> {
  return typeof value === "object" && value !== null && "id" in value && "type" in value;
}

function scalarDescriptor(value: NumericValue): ValueDescriptor {
  return descriptor(value);
}

/** A linear, single-assignment builder for the 16 VM registers. */
export class FinancialProgram {
  readonly capabilities: Map<number, Capability>;
  readonly instructions: IrInstruction[] = [];
  private readonly entries = new Map<number, Entry>();
  private nextRegister = 0;

  readonly aave: AaveFacade;
  readonly uniswap: UniswapFacade;
  readonly erc20: Erc20Facade;
  readonly eth: EthFacade;
  readonly balanceSheet: BalanceSheetFacade;

  constructor(options: ProgramOptions = {}) {
    this.capabilities = new Map(DEFAULT_CAPABILITIES.map((capability) => [capability.id, capability]));
    if (options.capabilities) for (const capability of options.capabilities) this.capabilities.set(capability.id, capability);
    this.aave = new AaveFacade(this);
    this.uniswap = new UniswapFacade(this);
    this.erc20 = new Erc20Facade(this);
    this.eth = new EthFacade(this);
    this.balanceSheet = new BalanceSheetFacade(this);
  }

  get catalog(): CapabilityCatalog { return this.capabilities; }

  constant<T extends Amount | Ratio>(value: T, label?: string): Register<T> {
    const output = this.allocate(value, label);
    this.push({ opcode: Opcode.LOAD_CONST, inputA: UNUSED_REGISTER, inputB: UNUSED_REGISTER, output: output.id, capability: 0, data: "0x" }, {
      resultType: scalarDescriptor(value), params: { value: this.binding(value) },
    });
    return output;
  }

  add<T extends Amount>(left: ValueInput<T>, right: ValueInput<T>, label?: string): Register<T> {
    return this.arithmetic(Opcode.ADD, left, right, label);
  }

  subtract<T extends Amount | Balance>(left: ValueInput<T>, right: ValueInput<T>, label?: string): Register<Amount<T extends Amount<infer A> ? A : T extends Balance<infer B> ? B : string>> {
    this.assertSameDimension(left, right, "SUB");
    const token_ = this.tokenOf(left);
    const result = amount(token_, 0n) as Amount<T extends Amount<infer A> ? A : T extends Balance<infer B> ? B : string>;
    const output = this.allocate(result, label);
    this.pushBinary(Opcode.SUB, left, right, output, { resultType: scalarDescriptor(result) });
    return output;
  }

  multiply(left: ValueInput<Amount>, right: ValueInput<Ratio>, label?: string): Register<Amount> {
    const scaledProduct = this.arithmetic(Opcode.MUL, left, right, undefined, true);
    return this.arithmetic(Opcode.DIV, scaledProduct, ratio(10n ** 18n), label, true);
  }

  divide(left: ValueInput<Amount>, right: ValueInput<Ratio>, label?: string): Register<Amount> {
    const scaledNumerator = this.arithmetic(Opcode.MUL, left, ratio(10n ** 18n), undefined, true);
    return this.arithmetic(Opcode.DIV, scaledNumerator, right, label, true);
  }

  delta<T extends string>(after: Register<Balance<T>>, before: Register<Balance<T>>, label?: string): Register<Amount<T>> {
    return this.subtract(after, before, label ?? `${after.type.token.symbol} received`);
  }

  assertEq(left: ValueInput<NumericValue>, right: ValueInput<NumericValue>): void { this.assert(Opcode.ASSERT_EQ, "=", left, right); }
  assertGte(left: ValueInput<NumericValue>, right: ValueInput<NumericValue>): void { this.assert(Opcode.ASSERT_GTE, ">=", left, right); }
  assertLte(left: ValueInput<NumericValue>, right: ValueInput<NumericValue>): void { this.assert(Opcode.ASSERT_LTE, "<=", left, right); }

  /** Protocol helpers use this to add a capability-gated adapter action. */
  action<T extends NumericValue>(
    capability: number, action: string, params: Record<string, Binding | undefined>, result: T, label?: string,
  ): Register<T> {
    this.capability(capability, "action", action);
    const output = this.allocate(result, label);
    const [inputA, inputB] = this.registerInputs(params);
    this.push({ opcode: Opcode.EXEC, inputA, inputB, output: output.id, capability, data: "0x" }, {
      capabilityKind: "action", protocol: this.capabilities.get(capability)?.protocol, action, params,
      resultType: scalarDescriptor(result),
    });
    return output;
  }

  inspect<T extends NumericValue>(capability: number, action: string, params: Record<string, Binding | undefined>, result: T, label?: string): Register<T> {
    this.capability(capability, "inspector", action);
    const output = this.allocate(result, label);
    const [inputA, inputB] = this.registerInputs(params);
    this.push({ opcode: Opcode.INSPECT, inputA, inputB, output: output.id, capability, data: "0x" }, {
      capabilityKind: "inspector", protocol: this.capabilities.get(capability)?.protocol, action, params, resultType: scalarDescriptor(result),
    });
    return output;
  }

  binding<T extends NumericValue>(value: ValueInput<T>): Binding {
    if (isRegister(value)) { this.require(value); return { register: value.id }; }
    if (value.kind === "ratio") return { literal: value.value };
    return { literal: value.value, token: value.token.symbol, decimals: value.token.decimals };
  }

  /** Bind an amount only after verifying that it belongs to the action's concrete token. */
  assetBinding<T extends string>(asset: Token<T>, value: ValueInput<Amount<T>>, operation: string): Binding {
    this.assertSameDimension(value, amount(asset, 0n), operation);
    return this.binding(value);
  }

  private arithmetic<T extends Amount>(opcode: Opcode, left: ValueInput<T>, right: ValueInput<T> | ValueInput<Ratio>, label?: string, allowRatio = false): Register<T> {
    if (!allowRatio) this.assertSameDimension(left, right as ValueInput<T>, "arithmetic");
    else { this.requireInput(left); this.requireInput(right); }
    const result = amount(this.tokenOf(left), 0n) as T;
    const output = this.allocate(result, label);
    this.pushBinary(opcode, left, right, output, { resultType: scalarDescriptor(result) });
    return output;
  }

  private assert(opcode: Opcode, operator: "=" | ">=" | "<=", left: ValueInput<NumericValue>, right: ValueInput<NumericValue>): void {
    this.assertSameDimension(left, right, `ASSERT_${operator}`);
    this.push({ opcode, inputA: this.input(left), inputB: this.input(right), output: UNUSED_REGISTER, capability: 0, data: "0x" }, {
      assertion: { operator, left: this.describeInput(left), right: this.describeInput(right) },
    });
  }

  private pushBinary(opcode: Opcode, left: ValueInput<NumericValue>, right: ValueInput<NumericValue>, output: Register, metadata: InstructionMetadata): void {
    this.push({ opcode, inputA: this.input(left), inputB: this.input(right), output: output.id, capability: 0, data: "0x" }, metadata);
  }
  private push(instruction: IrInstruction, metadata: InstructionMetadata): void { this.instructions.push({ ...instruction, metadata }); }
  private allocate<T extends NumericValue>(type: T, label?: string): Register<T> {
    if (this.nextRegister === REGISTER_COUNT) throw new Error("program exceeds the 16-register VM limit");
    const ref = register(this.nextRegister++, type, label);
    this.entries.set(ref.id, { ref, assigned: true });
    return ref;
  }
  private require<T extends NumericValue>(ref: Register<T>): void {
    const entry = this.entries.get(ref.id);
    if (!entry || entry.ref !== ref || !entry.assigned) throw new Error(`register r${ref.id} does not belong to this program`);
  }
  private requireInput<T extends NumericValue>(value: ValueInput<T>): void { if (isRegister(value)) this.require(value); }
  private input<T extends NumericValue>(value: ValueInput<T>): number { return isRegister(value) ? (this.require(value), value.id) : this.constant(value).id; }
  private registerInputs(params: Record<string, Binding | undefined>): [number, number] {
    const refs = Object.values(params).flatMap((value) => typeof value === "object" && value !== null && "register" in value ? [value.register] : []);
    return [refs[0] ?? UNUSED_REGISTER, refs[1] ?? UNUSED_REGISTER];
  }
  private describeInput<T extends NumericValue>(value: ValueInput<T>): ValueDescriptor {
    if (!isRegister(value)) return scalarDescriptor(value);
    const described = scalarDescriptor(value.type);
    delete described.value;
    return { ...described, expression: value.label ?? `r${value.id}` };
  }
  private tokenOf<T extends Amount | Balance>(value: ValueInput<T>): Token {
    const type = isRegister(value) ? value.type : value;
    return type.token;
  }
  private assertSameDimension(left: ValueInput<NumericValue>, right: ValueInput<NumericValue>, operation: string): void {
    this.requireInput(left); this.requireInput(right);
    const a = isRegister(left) ? left.type : left;
    const b = isRegister(right) ? right.type : right;
    const aToken = a.kind === "ratio" ? undefined : this.tokenIdentity(a.token);
    const bToken = b.kind === "ratio" ? undefined : this.tokenIdentity(b.token);
    const quantity = (kind: string) => kind === "amount" || kind === "balance" || kind === "debt";
    if ((a.kind === "ratio") !== (b.kind === "ratio") || (quantity(a.kind) !== quantity(b.kind)) || aToken !== bToken) {
      throw new Error(`${operation} requires compatible value types (${a.kind}${aToken ? `<${aToken}>` : ""} vs ${b.kind}${bToken ? `<${bToken}>` : ""})`);
    }
  }
  private tokenIdentity(value: Token): string {
    const address = value.address?.toLowerCase() ?? "no-address";
    return `${value.chainId ?? "no-chain"}:${address}:${value.symbol}:${value.decimals}`;
  }
  private capability(id: number, kind: "action" | "inspector", action: string): void {
    const found = this.capabilities.get(id);
    if (!found) throw new Error(`unknown capability ${id}`);
    if (found.kind !== kind || found.action !== action) throw new Error(`capability ${id} is not ${kind}:${action}`);
  }
}

export class AaveFacade {
  private readonly program: FinancialProgram;
  constructor(program: FinancialProgram) { this.program = program; }
  supply<T extends string>(args: { asset: Token<T>; amount: ValueInput<Amount<T>>; onBehalfOf?: Address }): Register<Amount<T>> {
    return this.program.action(100, "supply", { asset: args.asset.symbol, assetAddress: args.asset.address, amount: this.program.assetBinding(args.asset, args.amount, "Aave supply"), onBehalfOf: args.onBehalfOf }, amount(args.asset, 0n));
  }
  borrow<T extends string>(args: { asset: Token<T>; amount: ValueInput<Amount<T>>; interestRateMode?: number; onBehalfOf?: Address }): Register<Amount<T>> {
    return this.program.action(101, "borrow", { asset: args.asset.symbol, assetAddress: args.asset.address, amount: this.program.assetBinding(args.asset, args.amount, "Aave borrow"), interestRateMode: args.interestRateMode ?? 2, onBehalfOf: args.onBehalfOf }, amount(args.asset, 0n));
  }
  repay<T extends string>(args: { asset: Token<T>; amount: ValueInput<Amount<T>>; interestRateMode?: number; onBehalfOf?: Address }): Register<Amount<T>> {
    return this.program.action(102, "repay", { asset: args.asset.symbol, assetAddress: args.asset.address, amount: this.program.assetBinding(args.asset, args.amount, "Aave repay"), interestRateMode: args.interestRateMode ?? 2, onBehalfOf: args.onBehalfOf }, amount(args.asset, 0n));
  }
  healthFactor(account: Address): Register<Ratio> { return this.program.inspect(110, "healthFactor", { account }, ratio(0n), "healthFactor"); }
}

export class UniswapFacade {
  private readonly program: FinancialProgram;
  constructor(program: FinancialProgram) { this.program = program; }
  exactInputSingle<TIn extends string, TOut extends string>(args: {
    tokenIn: Token<TIn>; tokenOut: Token<TOut>; fee: number; amountIn: ValueInput<Amount<TIn>>; minAmountOut: ValueInput<Amount<TOut>>; deadline: bigint;
  }): Register<Amount<TOut>> {
    return this.program.action(200, "exactInputSingle", {
      tokenIn: args.tokenIn.symbol, tokenInAddress: args.tokenIn.address, tokenOut: args.tokenOut.symbol, tokenOutAddress: args.tokenOut.address,
      fee: args.fee,
      amountIn: this.program.assetBinding(args.tokenIn, args.amountIn, "Uniswap amountIn"),
      minAmountOut: this.program.assetBinding(args.tokenOut, args.minAmountOut, "Uniswap minAmountOut"),
      deadline: args.deadline,
    }, amount(args.tokenOut, 0n));
  }
}

export class Erc20Facade {
  private readonly program: FinancialProgram;
  constructor(program: FinancialProgram) { this.program = program; }
  balance<T extends string>(asset: Token<T>, account: Address): Register<Balance<T>> {
    return this.program.inspect(10, "balance", { asset: asset.symbol, assetAddress: asset.address, account }, { kind: "balance", token: asset } as Balance<T>, `balance:${asset.symbol}`);
  }
}

export class EthFacade {
  private readonly program: FinancialProgram;
  constructor(program: FinancialProgram) { this.program = program; }
  balance(account: Address): Register<Balance<"ETH">> {
    return this.program.inspect(11, "balance", { account }, { kind: "balance", token: NATIVE_ETH } as Balance<"ETH">, "balance:ETH");
  }
}

export class BalanceSheetFacade {
  private readonly program: FinancialProgram;
  constructor(program: FinancialProgram) { this.program = program; }
  totalAssets(account: Address): Register<Balance<"NAV">> { return this.inspect(300, "totalAssets", account); }
  totalLiabilities(account: Address): Register<Debt<"NAV">> {
    return this.program.inspect(301, "totalLiabilities", { account }, { kind: "debt", token: token("NAV") } as Debt<"NAV">, "totalLiabilities");
  }
  nav(account: Address): Register<Balance<"NAV">> { return this.inspect(302, "nav", account); }
  grossExposure(account: Address): Register<Balance<"NAV">> { return this.inspect(303, "grossExposure", account); }
  assertNavDeltaGte(before: Register<Balance<"NAV">>, after: Register<Balance<"NAV">>, minimum: ValueInput<Amount<"NAV">>): void {
    this.program.assertGte(this.program.delta(after, before, "navDelta"), minimum);
  }
  private inspect(capability: number, action: string, account: Address): Register<Balance<"NAV">> {
    return this.program.inspect(capability, action, { account }, { kind: "balance", token: token("NAV") } as Balance<"NAV">, action);
  }
}

export function program(options?: ProgramOptions): FinancialProgram { return new FinancialProgram(options); }
