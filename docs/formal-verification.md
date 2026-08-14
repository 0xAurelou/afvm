# Verification strategy

The Financial VM uses Foundry for concrete, fuzz, and stateful invariant testing, and Halmos for
bounded symbolic execution of the compiled contracts. The symbolic suite is the single formal
verification lane for opcode behavior, interpreter composition, and capability confinement.

## Test matrix

| Problem | Tool | Repository surface | What is checked |
| --- | --- | --- | --- |
| Unit testing | Foundry | `test/unit/` | Every opcode, assertion error, register validation, bindings, capability states, call kind, ownership, and atomic rollback |
| Fuzzing | Foundry | `test/fuzz/` | Arithmetic domains, revert boundaries, composition, bindings, token movement, inspector isolation, Aave lifecycle, and Uniswap exact-input behavior |
| Stateful invariants | Foundry | `test/invariant/` | Capability isolation, atomicity, action accounting, and no persistent VM execution state |
| Quick symbolic testing | Halmos | `test/symbolic/ExecutorSymbolic.t.sol` | Fixed-length opcode programs over symbolic scalar inputs, register isolation, bindings, capability confinement, and rollback |
| VM opcode semantics | Halmos | `test/symbolic/ExecutorSymbolic.t.sol` | All ten opcodes, including arithmetic failure domains and false assertion relations |
| Interpreter correctness | Halmos | `test/symbolic/ExecutorSymbolic.t.sol` | Register flow, fresh executions, exact binding substitution, and transactional composition |
| Compiled contract behavior | Halmos | `test/symbolic/ExecutorSymbolic.t.sol` | Symbolic EVM execution of the compiled Executor and its capability calls for the bounded harness shapes |
| Capability confinement | Halmos | `test/symbolic/ExecutorSymbolic.t.sol` | Registered target selection, disabled and unknown capabilities, action/inspector separation, and owner restriction |
| Program composition | Halmos | `test/symbolic/ExecutorSymbolic.t.sol` | Multi-instruction results, register isolation across and within executions, and postcondition rollback |

## Local commands

Run deterministic, fuzz, integration, and invariant tests:

```sh
HTTP_PROXY= HTTPS_PROXY= ALL_PROXY= forge test --offline
```

Run all 24 bounded Halmos obligations:

```sh
HTTP_PROXY= HTTPS_PROXY= ALL_PROXY= \
  FOUNDRY_PROFILE=halmos halmos \
  --contract ExecutorSymbolicTest \
  --forge-build-out out/halmos \
  --solver-command z3 \
  --solver-timeout-assertion 30000 \
  --solver-threads 1 \
  --no-status
```

The `halmos` Foundry profile always emits AST artifacts into `out/halmos`; this avoids stale
non-AST build output after ordinary Forge tests. The explicit `z3` override works when the solver
is on `PATH` and avoids a Halmos 0.2.6 path-splitting issue on local tool directories containing
spaces; omit that flag when Halmos's default solver path is already usable. CI installs the pinned
Halmos version and runs the same contract on every relevant pull request.

## Boundedness and status

The VM accepts a dynamic instruction array, but each symbolic harness constructs a fixed-length
program. Symbolic scalar operands still range over their declared domains; the bound applies to
program length and dynamic calldata shape. These suites therefore establish the semantics of the
covered instruction shapes and compositions, not induction over an arbitrary-length program.

The suite contains 24 passing obligations. This is bounded symbolic verification, not an inductive
proof for arbitrary program lengths or arbitrary dynamic adapter calldata. Protocol fork behavior
continues to be covered by Foundry integration tests rather than the symbolic harness.
