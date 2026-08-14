# Financial VM SDK

This package builds a typed, linear Financial VM IR with no runtime dependencies. It targets
the Solidity `Instruction { opcode, inputA, inputB, output, capability, data }` layout and
allocates at most sixteen single-assignment registers.

`compileProgram(program)` produces canonical IR and empty external-call data (`0x`) on purpose:
adapter calldata is protocol-specific and is not faked by JSON encoding. Before execution, inject
an ABI-aware `ParameterEncoder` into `compileProgram(program, encoder)`. The original symbolic
bindings remain in instruction metadata for analysis and audit UI.

Run its tests with `npm test` (Node 22+): it uses native TypeScript type stripping, not a build
step. `simulate` is deliberately only an injected `eth_call` wrapper. Because `eth_call` never
persists state, post-state must be derived from registers populated by inspectors inside the
simulated program; `afterFromResult` receives those decoded registers and cannot imply that a
second RPC read observes transient state.

```ts
const p = new FinancialProgram();
const borrowed = p.aave.borrow({ asset: USDC, amount: amount(USDC, 10_000n * 10n ** 6n) });
const before = p.erc20.balance(WETH, executor);
p.uniswap.exactInputSingle({
  tokenIn: USDC,
  tokenOut: WETH,
  fee: 500,
  amountIn: borrowed,
  minAmountOut: amount(WETH, 28n * 10n ** 17n),
  deadline,
});
const received = p.delta(p.erc20.balance(WETH, executor), before);
p.assertGte(received, amount(WETH, 28n * 10n ** 17n));

const compiled = compileProgram(p, encodeExecutorParameters);
const scope = analyze({ instructions: p.instructions });
```

The analyzer reports unique state-changing actions, touched financial protocols/assets, maximum
literal borrow, explicit recipients, and symbolic postconditions such as
`WETH received >= 2.8 WETH`.

`PackedEncoder` is opt-in and preserves dynamic instruction data separately. Its bytes32 header
uses opcode[8], capability[16], inputA[8], inputB[8], output[8], flags[8], dataOffset[32], then
168 reserved zero bits.
