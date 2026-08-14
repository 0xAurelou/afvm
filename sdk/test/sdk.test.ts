import assert from "node:assert/strict";
import test from "node:test";
import {
  CompileError, DEFAULT_CAPABILITIES, FinancialProgram, Opcode, analyze, amount, compileProgram,
  encodeExecutorParameters, packInstruction, ratio, simulate, token, unpackInstruction,
} from "../src/index.ts";

const WETH = token("WETH", { address: "0x0000000000000000000000000000000000000001" });
const USDC = token("USDC", { address: "0x0000000000000000000000000000000000000002", decimals: 6 });
const ACCOUNT = "0x00000000000000000000000000000000000000aa" as const;

function leveragedProgram(): FinancialProgram {
  const p = new FinancialProgram();
  p.aave.supply({ asset: WETH, amount: amount(WETH, 10n * 10n ** 18n) });
  const borrowed = p.aave.borrow({ asset: USDC, amount: amount(USDC, 10_000n * 10n ** 6n) });
  const before = p.erc20.balance(WETH, ACCOUNT);
  p.uniswap.exactInputSingle({ tokenIn: USDC, tokenOut: WETH, fee: 500, amountIn: borrowed, minAmountOut: amount(WETH, 28n * 10n ** 17n), deadline: 1_900_000_000n });
  const after = p.erc20.balance(WETH, ACCOUNT);
  const received = p.delta(after, before);
  p.assertGte(received, amount(WETH, 28n * 10n ** 17n));
  p.aave.supply({ asset: WETH, amount: received });
  const hf = p.aave.healthFactor(ACCOUNT);
  p.assertGte(hf, ratio(15n * 10n ** 17n));
  return p;
}

test("the complete financial program compiles to canonical IR and Executor ABI data", () => {
  const p = leveragedProgram();
  const canonical = compileProgram(p);
  assert.equal(canonical.encoding, "canonical");
  assert.equal(canonical.instructions.length, 12);
  assert.ok(canonical.instructions.every((instruction) => instruction.output < 16 || instruction.output === 255));
  const encoded = compileProgram(p, encodeExecutorParameters);
  assert.equal(encoded.encoding, "adapter-encoded");
  assert.ok(encoded.instructions.filter((instruction) => instruction.opcode === Opcode.EXEC).every((instruction) => instruction.data.length > 2));
});

test("cross-token arithmetic fails before a chain call", () => {
  const p = new FinancialProgram();
  assert.throws(() => p.add(amount(WETH, 1n), amount(USDC, 1n)), /compatible value types/);
});

test("token identity includes address, chain, and decimals", () => {
  const canonical = token("USDC", { address: "0x0000000000000000000000000000000000000010", chainId: 1, decimals: 6 });
  const wrongAddress = token("USDC", { address: "0x0000000000000000000000000000000000000011", chainId: 1, decimals: 6 });
  const wrongChain = token("USDC", { address: canonical.address, chainId: 10, decimals: 6 });
  const wrongDecimals = token("USDC", { address: canonical.address, chainId: 1, decimals: 18 });
  for (const incompatible of [wrongAddress, wrongChain, wrongDecimals]) {
    const p = new FinancialProgram();
    assert.throws(() => p.add(amount(canonical, 1n), amount(incompatible, 1n)), /compatible value types/);
    assert.throws(
      () => p.aave.supply({ asset: canonical, amount: amount(incompatible, 1n) }),
      /Aave supply requires compatible value types/,
    );
  }
});

test("fixed-point ratio arithmetic lowers with 1e18 scaling", () => {
  const multiplied = new FinancialProgram();
  const product = multiplied.multiply(amount(WETH, 2n * 10n ** 18n), ratio(15n * 10n ** 17n));
  assert.equal(evaluate(compiledInstructions(multiplied))[product.id], 3n * 10n ** 18n);

  const divided = new FinancialProgram();
  const quotient = divided.divide(amount(WETH, 3n * 10n ** 18n), ratio(15n * 10n ** 17n));
  assert.equal(evaluate(compiledInstructions(divided))[quotient.id], 2n * 10n ** 18n);
});

test("registers are single assignment and capped at sixteen", () => {
  const p = new FinancialProgram();
  for (let i = 0; i < 16; i++) p.constant(amount(WETH, BigInt(i)));
  assert.throws(() => p.constant(amount(WETH, 17n)), /16-register/);
  const rogue = { id: 0, type: amount(WETH, 0n) } as const;
  assert.throws(() => p.assertEq(rogue, amount(WETH, 0n)), /does not belong/);
});

test("compiler rejects unknown capabilities and opcode/capability kind mismatches", () => {
  const missing = { instructions: [{ opcode: Opcode.EXEC, inputA: 255, inputB: 255, output: 0, capability: 77, data: "0x" as const }] };
  assert.throws(() => compileProgram({ ...missing, catalog: new Map(DEFAULT_CAPABILITIES.map((x) => [x.id, x])) }), CompileError);
  const wrong = { instructions: [{ opcode: Opcode.EXEC, inputA: 255, inputB: 255, output: 0, capability: 10, data: "0x" as const }] };
  assert.throws(() => compileProgram({ ...wrong, catalog: new Map(DEFAULT_CAPABILITIES.map((x) => [x.id, x])) }), /expected action/);
});

test("default catalog exactly matches the deployed eleven-capability matrix", () => {
  assert.deepEqual(
    DEFAULT_CAPABILITIES.map(({ id, kind, protocol, action }) => ({ id, kind, protocol, action })),
    [
      { id: 1, kind: "action", protocol: "ERC20", action: "transfer" },
      { id: 10, kind: "inspector", protocol: "ERC20", action: "balance" },
      { id: 11, kind: "inspector", protocol: "ETH", action: "balance" },
      { id: 100, kind: "action", protocol: "Aave V3", action: "supply" },
      { id: 101, kind: "action", protocol: "Aave V3", action: "borrow" },
      { id: 102, kind: "action", protocol: "Aave V3", action: "repay" },
      { id: 110, kind: "inspector", protocol: "Aave V3", action: "healthFactor" },
      { id: 111, kind: "inspector", protocol: "Aave V3", action: "totalCollateralBase" },
      { id: 112, kind: "inspector", protocol: "Aave V3", action: "totalDebtBase" },
      { id: 113, kind: "inspector", protocol: "Aave V3", action: "availableBorrowsBase" },
      { id: 200, kind: "action", protocol: "Uniswap V3", action: "exactInputSingle" },
    ],
  );
});

test("encoder uses deployed ERC20 transfer and Aave inspector ABI shapes", () => {
  const transfer = new FinancialProgram();
  const amountRegister = transfer.constant(amount(WETH, 7n));
  transfer.action(
    1,
    "transfer",
    { token: WETH.symbol, tokenAddress: WETH.address, amount: transfer.binding(amountRegister), recipient: ACCOUNT },
    amount(WETH, 0n),
  );
  const transferInstruction = compileProgram(transfer, encodeExecutorParameters).instructions.find((instruction) => instruction.capability === 1)!;
  assert.deepEqual(decodeEnvelope(transferInstruction.data), {
    params: `${addressWord(WETH.address!)}${"0".repeat(64)}${addressWord(ACCOUNT)}`,
    bindings: [{ offset: 32, registerIndex: amountRegister.id }],
  });

  const aave = new FinancialProgram();
  const shapes = [
    [111, "totalCollateralBase"],
    [112, "totalDebtBase"],
    [113, "availableBorrowsBase"],
  ] as const;
  for (const [capability, action] of shapes) aave.inspect(capability, action, { account: ACCOUNT }, ratio(0n));
  const compiled = compileProgram(aave, encodeExecutorParameters).instructions.filter((instruction) => instruction.opcode === Opcode.INSPECT);
  assert.deepEqual(compiled.map((instruction) => instruction.capability), [111, 112, 113]);
  for (const instruction of compiled) {
    assert.deepEqual(decodeEnvelope(instruction.data), { params: addressWord(ACCOUNT), bindings: [] });
  }
});

test("analyzer returns exact human-readable scope", () => {
  const result = analyze({ instructions: leveragedProgram().instructions });
  assert.deepEqual(result, {
    protocols: ["Aave V3", "Uniswap V3"],
    assets: ["WETH", "USDC"],
    actions: ["supply", "borrow", "swap"],
    maxBorrow: "10000 USDC",
    recipients: [],
    postconditions: ["WETH received >= 2.8 WETH", "healthFactor >= 1.5"],
  });
});

test("analyzer conservatively aggregates repeated and dynamic borrows", () => {
  const literal = new FinancialProgram();
  literal.aave.borrow({ asset: USDC, amount: amount(USDC, 6_000n * 10n ** 6n) });
  literal.aave.borrow({ asset: USDC, amount: amount(USDC, 7_000n * 10n ** 6n) });
  assert.equal(analyze({ instructions: literal.instructions }).maxBorrow, "13000 USDC");

  const dynamic = new FinancialProgram();
  const first = dynamic.aave.borrow({ asset: USDC, amount: amount(USDC, 1_000n * 10n ** 6n) });
  dynamic.aave.borrow({ asset: USDC, amount: first });
  assert.equal(
    analyze({ instructions: dynamic.instructions }).maxBorrow,
    "1000 USDC plus register-bound amount",
  );
});

test("simulator derives post-state from eth_call return registers", async () => {
  const calls: unknown[][] = [];
  const output = await simulate({ request: async (method, params) => { calls.push([method, ...params]); return "0x1234"; } }, {
    call: { to: ACCOUNT, data: "0xabcd", from: ACCOUNT },
    decodeRegisters: (data) => [data],
    project: {
      before: () => ({ weth: "10", source: "canonical" }),
      afterFromResult: (registers, returnData) => ({ weth: registers[0], source: returnData }),
    },
  });
  assert.deepEqual(calls, [["eth_call", { to: ACCOUNT, data: "0xabcd", from: ACCOUNT }, "latest"]]);
  assert.deepEqual(output, {
    before: { weth: "10", source: "canonical" },
    after: { weth: "0x1234", source: "0x1234" },
    registers: ["0x1234"],
    returnData: "0x1234",
  });
});

test("packed headers round trip and enforce field bounds", () => {
  const instruction = { opcode: Opcode.EXEC, capability: 200, inputA: 2, inputB: 3, output: 4, data: "0xdead" as const };
  const packed = packInstruction({ instruction, flags: 7, dataOffset: 64 });
  assert.deepEqual(unpackInstruction(packed), { instruction: { opcode: 0, capability: 200, inputA: 2, inputB: 3, output: 4 }, flags: 7, dataOffset: 64 });
  assert.throws(() => packInstruction({ instruction: { ...instruction, capability: 65536 } }), /out of bounds/);
});

function addressWord(address: string): string { return address.slice(2).toLowerCase().padStart(64, "0"); }

function compiledInstructions(program: FinancialProgram) {
  return compileProgram(program).instructions;
}

function evaluate(instructions: ReturnType<typeof compiledInstructions>): bigint[] {
  const registers = Array<bigint>(16).fill(0n);
  for (const instruction of instructions) {
    if (instruction.opcode === Opcode.LOAD_CONST) registers[instruction.output] = BigInt(instruction.data);
    else if (instruction.opcode === Opcode.ADD) registers[instruction.output] = registers[instruction.inputA] + registers[instruction.inputB];
    else if (instruction.opcode === Opcode.SUB) registers[instruction.output] = registers[instruction.inputA] - registers[instruction.inputB];
    else if (instruction.opcode === Opcode.MUL) registers[instruction.output] = registers[instruction.inputA] * registers[instruction.inputB];
    else if (instruction.opcode === Opcode.DIV) registers[instruction.output] = registers[instruction.inputA] / registers[instruction.inputB];
  }
  return registers;
}

function decodeEnvelope(data: `0x${string}`): { params: string; bindings: Array<{ offset: number; registerIndex: number }> } {
  const word = (byteOffset: number) => BigInt(`0x${data.slice(2 + byteOffset * 2, 2 + (byteOffset + 32) * 2)}`);
  const paramsOffset = Number(word(0));
  const paramsLength = Number(word(paramsOffset));
  const params = data.slice(2 + (paramsOffset + 32) * 2, 2 + (paramsOffset + 32 + paramsLength) * 2);
  const bindingsOffset = Number(word(32));
  const bindingCount = Number(word(bindingsOffset));
  const bindings = Array.from({ length: bindingCount }, (_, index) => {
    const base = bindingsOffset + 32 + index * 64;
    return { offset: Number(word(base)), registerIndex: Number(word(base + 32)) };
  });
  return { params, bindings };
}
