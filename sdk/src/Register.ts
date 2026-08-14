import type { NumericValue, Register } from "./types.ts";

export const REGISTER_COUNT = 16;
export const UNUSED_REGISTER = 255;

export function register<T extends NumericValue>(id: number, type: T, label?: string): Register<T> {
  if (!Number.isInteger(id) || id < 0 || id >= REGISTER_COUNT) {
    throw new Error(`register ${id} is outside the 16-register VM`);
  }
  return { id, type, label };
}
