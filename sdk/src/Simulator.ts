import type { Address, Hex } from "./types.ts";

export interface JsonRpcTransport { request<T>(method: "eth_call", params: unknown[]): Promise<T>; }
export type SimulationCall = { to: Address; data: Hex; from?: Address; value?: Hex; blockTag?: string };
export type SimulationOptions<TState, TRegisters> = {
  call: SimulationCall;
  decodeRegisters: (returnData: Hex) => TRegisters;
  /** User-controlled state projection; it is not a simulator and causes no RPC calls itself. */
  project: { before: () => TState | Promise<TState>; after: () => TState | Promise<TState> };
};

/** Thin `eth_call` wrapper for forked or node-backed simulation; never sends a transaction. */
export async function simulate<TState, TRegisters>(transport: JsonRpcTransport, options: SimulationOptions<TState, TRegisters>) {
  const before = await options.project.before();
  const { blockTag = "latest", ...transaction } = options.call;
  const returnData = await transport.request<Hex>("eth_call", [transaction, blockTag]);
  const registers = options.decodeRegisters(returnData);
  const after = await options.project.after();
  return { before, after, registers, returnData };
}
