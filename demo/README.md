# AFVM public demo

This is a 5–7 minute walkthrough for vault curators and DeFi engineers familiar with Weiroll.

The demo's central claim is simple:

> Weiroll sequences protocol calls. AFVM sequences typed financial intent, measures the resulting
> state, and commits only if explicit risk conditions pass.

Run the interactive demo from the repository root:

```sh
bash demo/run-demo.sh
```

The launcher opens a full-screen terminal policy lab. Use `↑↓`/`j`/`k` to choose an intent, `Enter`
to open the policy, `p` to inspect the compiled instruction payloads, `s` to simulate, and `r` to
rehearse the failing rollback path. `?` opens the keyboard guide and `q` exits. The UI keeps the
intent, static scope, program instructions, payload detail, and simulation state in separate views
so the audience can follow what changes at each stage.

The payload inspector shows the Solidity-shaped instructions, the actual ABI-encoded adapter
envelope, register bindings, protocol/action metadata, and wrapped raw bytes. The simulator shows
the before state, transient attempted state, and committed state; on failure, the attempted state
is visibly discarded and the final state returns to the before snapshot.

At launch, the TUI fetches the current ETH/USD spot quote from Coinbase and uses it for the
simulation. The quote is shown in the policy preview and swap trace. Set `AFVM_ETH_USD` only when
you need a repeatable test fixture; normal presentations use the live quote.

The second half runs against deterministic local mocks:

1. Supply 10 WETH to Aave.
2. Borrow 10,000 USDC.
3. Swap the USDC for WETH on Uniswap.
4. Measure the WETH balance delta.
5. Resupply the measured WETH.
6. Require at least 2.8 WETH received and a health factor of at least 1.5.

The deterministic Uniswap model applies the fetched ETH/USD quote, so the WETH output and
collateral update with the market price. The successful case leaves no executor
token balances. The failing case uses an impossible health-factor threshold and proves that the
collateral, debt, swap, and balances all roll back atomically.

For a non-interactive SDK-only preview, run:

```sh
node --experimental-strip-types demo/leveraged-position.ts
```

The capability firewall is visible in the underlying program: external calls use registered
capability IDs for Aave, Uniswap, and inspectors rather than arbitrary target addresses and
selectors. The focused Foundry test is [AFVMDemo.t.sol](../test/demo/AFVMDemo.t.sol).

## Optional mainnet follow-up

The primary demo uses a live quote but does not execute against mainnet. A mainnet-fork walkthrough can use
the existing `MainnetForkTest`, but it requires `MAINNET_RPC_URL`, a pinned fork environment, and
live protocol liquidity. It should be presented as an optional realism pass rather than the core
demo.
