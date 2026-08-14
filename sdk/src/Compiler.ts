import { REGISTER_COUNT, UNUSED_REGISTER } from "./Register.ts";
import { Opcode, type Binding, type CapabilityCatalog, type Hex, type InstructionMetadata, type IrInstruction, type IrProgram, type ParameterEncoder, type Program, type ValueDescriptor } from "./types.ts";

export type CompiledProgram = {
  /** Canonical, serialisable IR. Adapter and inspector parameters remain in `metadata.params`. */
  program: IrProgram;
  /** Solidity-shaped instructions. External-call data is deliberately `0x` until encoded. */
  instructions: Program["instructions"];
  encoding: "canonical" | "adapter-encoded";
};

export class CompileError extends Error {}

/**
 * Validates a program independently of the builder. An encoder is injected because adapter
 * calldata is protocol-specific; the SDK never pretends that a JSON encoding is ABI calldata.
 */
export function compile(source: IrProgram, catalog: CapabilityCatalog, encoder?: ParameterEncoder): CompiledProgram {
  const defined = new Set<number>();
  const outputTypes = new Map<number, ValueDescriptor>();
  const instructions = source.instructions.map((raw, index) => {
    validateFieldBounds(raw, index);
    const metadata = raw.metadata;
    if (raw.opcode === Opcode.EXEC || raw.opcode === Opcode.INSPECT) {
      const capability = catalog.get(raw.capability);
      if (!capability) throw new CompileError(`instruction ${index}: unknown capability ${raw.capability}`);
      const kind = raw.opcode === Opcode.EXEC ? "action" : "inspector";
      if (capability.kind !== kind) throw new CompileError(`instruction ${index}: capability ${raw.capability} is ${capability.kind}, expected ${kind}`);
      if (metadata?.action && capability.action !== metadata.action) throw new CompileError(`instruction ${index}: capability ${raw.capability} cannot perform ${metadata.action}`);
      if (metadata?.capabilityKind && metadata.capabilityKind !== kind) throw new CompileError(`instruction ${index}: metadata kind does not match opcode`);
    } else if (raw.capability !== 0) {
      throw new CompileError(`instruction ${index}: non-external opcode cannot use a capability`);
    }

    for (const input of [raw.inputA, raw.inputB]) {
      if (input !== UNUSED_REGISTER && !defined.has(input)) throw new CompileError(`instruction ${index}: reads undefined register r${input}`);
    }
    validateOperationTypes(raw, index, outputTypes);
    for (const binding of Object.values(metadata?.params ?? {})) {
      if (typeof binding === "object" && binding !== null && "register" in binding && !defined.has(binding.register)) {
        throw new CompileError(`instruction ${index}: parameter binding reads undefined register r${binding.register}`);
      }
    }
    if (raw.output !== UNUSED_REGISTER) {
      if (defined.has(raw.output)) throw new CompileError(`instruction ${index}: register r${raw.output} is assigned twice`);
      defined.add(raw.output);
      if (metadata?.resultType) outputTypes.set(raw.output, metadata.resultType);
    }
    if (metadata?.assertion && !compatible(metadata.assertion.left, metadata.assertion.right)) {
      throw new CompileError(`instruction ${index}: assertion compares incompatible values`);
    }

    const data: Hex = raw.opcode === Opcode.LOAD_CONST
      ? loadConstData(metadata, index)
      : encoder && (raw.opcode === Opcode.EXEC || raw.opcode === Opcode.INSPECT)
        ? encoder(raw, metadata)
        : raw.data;
    if (!/^0x[0-9a-fA-F]*$/.test(data) || data.length % 2 !== 0) throw new CompileError(`instruction ${index}: encoder returned invalid hex`);
    return { opcode: raw.opcode, inputA: raw.inputA, inputB: raw.inputB, output: raw.output, capability: raw.capability, data };
  });
  return { program: structuredClone(source), instructions, encoding: encoder ? "adapter-encoded" : "canonical" };
}

export function compileProgram(source: { instructions: IrInstruction[]; catalog: CapabilityCatalog }, encoder?: ParameterEncoder): CompiledProgram {
  return compile({ instructions: source.instructions }, source.catalog, encoder);
}

/**
 * ABI encoder for the repository's current fixed-width adapters and inspectors. Dynamic amount
 * inputs become `DataBinding { offset, registerIndex }` entries and are patched by Executor.
 * It rejects symbols without an address instead of inventing calldata.
 */
export const encodeExecutorParameters: ParameterEncoder = (_instruction, metadata) => {
  if (!metadata?.action) throw new CompileError("external instruction has no action metadata");
  const p = metadata.params ?? {};
  let words: string[];
  let bindings: Array<{ offset: number; registerIndex: number }> = [];
  switch (metadata.action) {
    case "transfer":
      words = [addressWord(addressOf(p, "token")), valueWord(p.amount, 32, bindings), addressWord(addressOf(p, "recipient"))];
      break;
    case "supply":
      words = [addressWord(addressOf(p, "asset")), valueWord(p.amount, 32, bindings), addressWord(addressOf(p, "onBehalfOf", true))];
      break;
    case "borrow":
    case "repay":
      words = [addressWord(addressOf(p, "asset")), valueWord(p.amount, 32, bindings), uintWord(p.interestRateMode ?? 2), addressWord(addressOf(p, "onBehalfOf", true))];
      break;
    case "exactInputSingle":
      words = [
        addressWord(addressOf(p, "tokenIn")), addressWord(addressOf(p, "tokenOut")), uintWord(p.fee),
        valueWord(p.amountIn, 96, bindings), valueWord(p.minAmountOut, 128, bindings), uintWord(p.deadline),
      ];
      break;
    case "balance":
      words = metadata.protocol === "ETH" ? [addressWord(addressOf(p, "account"))] : [addressWord(addressOf(p, "asset")), addressWord(addressOf(p, "account"))];
      break;
    case "healthFactor":
    case "totalCollateralBase":
    case "totalDebtBase":
    case "availableBorrowsBase":
    case "totalAssets": case "totalLiabilities": case "nav": case "grossExposure":
      words = [addressWord(addressOf(p, "account"))];
      break;
    default:
      throw new CompileError(`no ABI encoder is registered for ${metadata.protocol ?? "unknown"}:${metadata.action}`);
  }
  return abiEncodeBytesAndBindings(`0x${words.join("")}`, bindings);
};

function validateFieldBounds(instruction: IrInstruction, index: number): void {
  if (!Number.isInteger(instruction.opcode) || instruction.opcode < Opcode.EXEC || instruction.opcode > Opcode.ASSERT_LTE) throw new CompileError(`instruction ${index}: invalid opcode`);
  for (const [name, value, limit] of [["inputA", instruction.inputA, 255], ["inputB", instruction.inputB, 255], ["output", instruction.output, 255], ["capability", instruction.capability, 65535]] as const) {
    if (!Number.isInteger(value) || value < 0 || value > limit) throw new CompileError(`instruction ${index}: ${name} out of range`);
  }
  for (const [name, value] of [["inputA", instruction.inputA], ["inputB", instruction.inputB], ["output", instruction.output]] as const) {
    if (value !== UNUSED_REGISTER && value >= REGISTER_COUNT) throw new CompileError(`instruction ${index}: ${name} must be r0-r15 or unused`);
  }
}

function compatible(a: ValueDescriptor, b: ValueDescriptor): boolean {
  const isQuantity = (kind: string) => kind === "amount" || kind === "balance" || kind === "debt";
  return (a.kind === "ratio" && b.kind === "ratio") || (isQuantity(a.kind) && isQuantity(b.kind) && sameAsset(a, b));
}

function sameAsset(a: ValueDescriptor, b: ValueDescriptor): boolean {
  return a.token === b.token
    && a.tokenAddress?.toLowerCase() === b.tokenAddress?.toLowerCase()
    && a.chainId === b.chainId
    && a.decimals === b.decimals;
}

function validateOperationTypes(instruction: IrInstruction, index: number, types: Map<number, ValueDescriptor>): void {
  if (instruction.opcode < Opcode.ADD || instruction.opcode > Opcode.DIV) return;
  const left = types.get(instruction.inputA);
  const right = types.get(instruction.inputB);
  const result = instruction.metadata?.resultType;
  if (!left || !right || !result) throw new CompileError(`instruction ${index}: arithmetic requires typed inputs and output`);
  const quantity = (kind: string) => kind === "amount" || kind === "balance" || kind === "debt";
  if (instruction.opcode === Opcode.ADD || instruction.opcode === Opcode.SUB) {
    if (!quantity(left.kind) || !quantity(right.kind) || !sameAsset(left, right) || result.kind !== "amount" || !sameAsset(result, left)) {
      throw new CompileError(`instruction ${index}: arithmetic has incompatible input/output types`);
    }
  } else if (!quantity(left.kind) || right.kind !== "ratio" || result.kind !== "amount" || !sameAsset(result, left)) {
    throw new CompileError(`instruction ${index}: arithmetic requires amount and ratio inputs`);
  }
}

function loadConstData(metadata: InstructionMetadata | undefined, index: number): Hex {
  const value = metadata?.params?.value;
  if (typeof value !== "object" || value === null || !("literal" in value) || typeof value.literal !== "bigint") {
    throw new CompileError(`instruction ${index}: LOAD_CONST requires a literal value`);
  }
  if (value.literal < 0n || value.literal >= 1n << 256n) throw new CompileError(`instruction ${index}: constant exceeds bytes32`);
  return `0x${value.literal.toString(16).padStart(64, "0")}`;
}

function addressOf(params: Record<string, Binding | undefined>, name: string, optional = false): string {
  const candidate = params[`${name}Address`] ?? params[name];
  if (candidate === undefined && optional) return "0x0000000000000000000000000000000000000000";
  if (typeof candidate !== "string" || !/^0x[0-9a-fA-F]{40}$/.test(candidate)) {
    throw new CompileError(`${name} must have a 20-byte address for ABI encoding`);
  }
  return candidate;
}
function addressWord(address: string): string { return address.slice(2).toLowerCase().padStart(64, "0"); }
function uintWord(value: Binding | undefined): string {
  const numeric = typeof value === "object" && value !== null && "literal" in value ? value.literal : value;
  if ((typeof numeric !== "number" && typeof numeric !== "bigint") || numeric < 0 || BigInt(numeric) >= 1n << 256n) throw new CompileError("expected uint256 ABI value");
  return BigInt(numeric).toString(16).padStart(64, "0");
}
function valueWord(value: Binding | undefined, offset: number, bindings: Array<{ offset: number; registerIndex: number }>): string {
  if (typeof value === "object" && value !== null && "register" in value) {
    if (!Number.isInteger(value.register) || value.register < 0 || value.register >= REGISTER_COUNT) throw new CompileError("binding references invalid register");
    bindings.push({ offset, registerIndex: value.register });
    return "0".repeat(64);
  }
  return uintWord(value);
}
/** ABI encodes `(bytes params, DataBinding[] bindings)` exactly as Executor decodes it. */
function abiEncodeBytesAndBindings(params: Hex, bindings: Array<{ offset: number; registerIndex: number }>): Hex {
  const body = params.slice(2);
  const bytesTail = `${uintWord(BigInt(body.length / 2))}${body.padEnd(Math.ceil(body.length / 64) * 64, "0")}`;
  const bindingsTail = `${uintWord(BigInt(bindings.length))}${bindings.map((binding) => `${uintWord(binding.offset)}${uintWord(binding.registerIndex)}`).join("")}`;
  const secondOffset = 64 + bytesTail.length / 2;
  return `0x${uintWord(64)}${uintWord(secondOffset)}${bytesTail}${bindingsTail}`;
}
