# Aurelou Financial VM

A capability-gated, linear financial interpreter for atomically applying protocol actions only
when the resulting state satisfies explicit constraints.

The VM has sixteen ephemeral `bytes32` registers, no jumps or loops, and no execution-specific
persistent state. Programs can load constants, perform checked integer arithmetic, invoke
allowlisted action adapters, read through allowlisted inspectors, and assert register relations.
Any failed action or postcondition reverts the complete transaction.

## Security model

- `Executor.execute` is owner-only because the executor custodies tokens and grants adapters
  allowances.
- Every external call resolves a `uint16` capability through `CapabilityRegistry`; programs never
  provide target addresses or selectors.
- Action capabilities use `call`; inspector capabilities use `staticcall`.
- Registered selectors isolate Aave supply, borrow, and repay as distinct permissions.
- Adapter parameters may bind ABI words to prior registers, enabling measured balance deltas to
  feed later actions.
- A reentrancy guard spans the whole program, while registers remain memory-only.

## Layout

```text
src/core/          interpreter, types, errors, capability registry
src/adapters/      ERC-20, Aave V3, and Uniswap V3 action adapters
src/inspectors/    ERC-20, ETH, Aave, and balance-sheet interfaces
src/mocks/         deterministic protocol fixtures
test/unit/         opcode, register, capability, and rollback tests
test/fuzz/         arithmetic, bindings, inspectors, and protocol adapter fuzz tests
test/integration/  adapter, leveraged-position, and optional mainnet-fork tests
test/invariant/    stateful atomicity and isolation invariants
test/symbolic/     bounded Halmos proofs for semantics, composition, and confinement
sdk/               typed TypeScript IR, compiler, analyzer, simulation, packed headers
benchmarks/        raw Solidity vs upstream Weiroll vs Financial VM
```

## Validation

```sh
HTTP_PROXY= HTTPS_PROXY= ALL_PROXY= forge test --offline
HTTP_PROXY= HTTPS_PROXY= ALL_PROXY= FOUNDRY_PROFILE=halmos halmos --contract ExecutorSymbolicTest --forge-build-out out/halmos --solver-command z3 --solver-timeout-assertion 30000 --solver-threads 1 --no-status
cd sdk && npm test
FOUNDRY_PROFILE=bench forge test --offline --gas-report -vv
```

See [docs/formal-verification.md](docs/formal-verification.md) for the obligation matrix,
boundedness assumptions, and proof-status boundary.

The pinned Aave/Uniswap fork tests are opt-in:

```sh
MAINNET_RPC_URL=https://... forge test --match-contract MainnetForkTest -vv
```

Without `MAINNET_RPC_URL`, they compile and skip. The deterministic integration test constructs a
leveraged position from 10 WETH, borrows 10,000 USDC, swaps it for WETH, measures the received
balance delta, resupplies it, and enforces the resulting health factor. A failing final health
assertion proves that every preceding protocol effect rolls back.

## SDK

The zero-dependency Node 22 package provides branded `Amount<Token>`, `Balance<Token>`, `Debt<Token>`,
and `Ratio` types; a single-assignment register builder; capability/type validation; ABI encoding
for the included adapters; static financial analysis; an `eth_call` simulation wrapper; and an
opt-in packed instruction header.

See [sdk/README.md](sdk/README.md) for encoding and simulation boundaries.

## Public demo

Run the interactive walkthrough for vault curators and DeFi engineers:

```sh
bash demo/run-demo.sh
```

It fetches a live ETH/USD quote at launch, previews a typed Aave/Uniswap leveraged-position policy,
simulates the successful path, and replays it with an impossible health-factor constraint to
demonstrate complete atomic rollback. Protocol execution remains local and simulated.
See [demo/README.md](demo/README.md) for the narrative and optional mainnet-fork follow-up.

## Production deployment

`Deploy` deploys the registry, executor, shipped adapters/inspectors, and the fixed capability
matrix. It validates the chain ID, requires bytecode for every configured dependency, and verifies
the Aave provider plus Uniswap factory/WETH identities before broadcasting. The broadcaster derived from
`DEPLOYER_PRIVATE_KEY` becomes the immutable registry and executor owner; `OWNER`, if supplied,
**must be that same address**. A Safe or a different owner cannot complete this EOA bootstrap.

Keep the following only in a local secret manager or untracked `.env`; never commit a private key
or `.env` file:

```sh
export DEPLOYER_PRIVATE_KEY='…' # production secret, not an Anvil key
export EXPECTED_CHAIN_ID=1
export AAVE_V3_POOL=0x...
export AAVE_V3_ADDRESSES_PROVIDER=0x...
export UNISWAP_V3_ROUTER=0x...
export UNISWAP_V3_FACTORY=0x...
export WRAPPED_NATIVE_TOKEN=0x...
# OWNER is optional; if set it must be vm.addr(DEPLOYER_PRIVATE_KEY).
export OWNER=0x...
export RPC_URL=https://...
```

First simulate the script, then broadcast after checking the logged addresses and selected chain:

```sh
forge script script/Deploy.s.sol:Deploy --rpc-url "$RPC_URL" -vvvv
forge script script/Deploy.s.sol:Deploy --rpc-url "$RPC_URL" --broadcast -vvvv
```

Verify each logged deployment with the block explorer configured for the target chain. For
example, the registry constructor arguments are the immutable owner and the executor arguments
are the registry followed by that same owner:

```sh
forge verify-contract --chain "$EXPECTED_CHAIN_ID" "$REGISTRY" src/core/CapabilityRegistry.sol:CapabilityRegistry \
  --constructor-args "$(cast abi-encode 'constructor(address)' "$OWNER")"
forge verify-contract --chain "$EXPECTED_CHAIN_ID" "$EXECUTOR" src/core/Executor.sol:Executor \
  --constructor-args "$(cast abi-encode 'constructor(address,address)' "$REGISTRY" "$OWNER")"
cast call "$REGISTRY" 'getCapability(uint16)((address,bytes4,uint8,bool))' 100 --rpc-url "$RPC_URL"
```

The script intentionally creates no token allowances or token balances. After deployment, the
immutable owner should approve only the exact token and adapter needed by a program, through
`Executor.approveToken(token, adapter, amount)`. For Aave use the Aave adapter; for Uniswap use
the Uniswap adapter—not the pool, router, or registry. Use narrowly bounded amounts, reset stale
allowances to zero, and verify them on-chain before execution:

```sh
cast call "$TOKEN" 'allowance(address,address)(uint256)' "$EXECUTOR" "$AAVE_ADAPTER" --rpc-url "$RPC_URL"
```

Before deployment, the script queries the Aave pool's `ADDRESSES_PROVIDER()` and the Uniswap
router's `factory()` and `WETH9()` getters and requires exact matches with the configured manifest
addresses. This prevents a code-bearing but incorrect protocol dependency from being wired into
the immutable adapters.

## Current boundaries

The Solidity executor still uses the readable struct encoding. Packed headers are implemented and
round-trip tested in the SDK but are not yet an execution entry point. Simulation delegates to
`eth_call`; there is intentionally no second EVM. Flash loans/callbacks and a concrete
protocol-aggregating balance-sheet implementation remain outside this version.
