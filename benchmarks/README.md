# Financial VM benchmark

The benchmark executes the same four protocol actions against deterministic mocks:

1. supply 10 WETH;
2. borrow 10,000 USDC;
3. swap the USDC for 2.91 WETH;
4. supply the received WETH.

Run it independently from the main test profile:

```sh
FOUNDRY_PROFILE=bench forge test --offline --gas-report -vv
```

The three lanes are raw Solidity, the upstream `weiroll/weiroll` VM, and this Financial VM. The
test also prints calldata and deployed executor bytecode sizes. These numbers are deterministic
mock baselines, not mainnet gas estimates. Compiler/planner wall-clock overhead is not reported:
the benchmark constructs all three programs in Solidity so it measures execution and encoding
size without conflating different JavaScript runtimes.

Observed with Foundry 1.5.1 and Solidity 0.8.33:

| Lane | Test gas | Calldata | Executor runtime code |
| --- | ---: | ---: | ---: |
| Raw Solidity | 316,185 | 4 bytes | 2,856 bytes |
| Weiroll | 331,043 | 260 bytes | 6,195 bytes |
| Financial VM | 396,403 | 2,212 bytes | 9,738 bytes |

| Feature | Raw | Weiroll | Financial VM |
| --- | :---: | :---: | :---: |
| Atomic multicall | yes | yes | yes |
| Reusable plans | custom | yes | yes |
| Financial typing | no | no | SDK |
| Capability analysis | no | limited | yes |
| Postconditions | custom | custom | native opcodes |
| State-delta assertions | custom | custom | primitive composition |
| Static financial analysis | no | no | yes |
