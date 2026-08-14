import { UNUSED_REGISTER } from "./Register.ts";
import type { Instruction } from "./types.ts";

/**
 * Fixed header layout, MSB first: opcode[8], capability[16], inputA[8], inputB[8],
 * output[8], flags[8], dataOffset[32], then 168 reserved zero bits. Dynamic data is separate.
 */
export type PackedFields = { instruction: Instruction; flags?: number; dataOffset?: number };
export type UnpackedFields = { instruction: Omit<Instruction, "data">; flags: number; dataOffset: number };
const UINT8 = 0xffn;
const UINT16 = 0xffffn;
const UINT32 = 0xffffffffn;

export function packInstruction({ instruction, flags = 0, dataOffset = 0 }: PackedFields): `0x${string}` {
  bounds(instruction.opcode, UINT8, "opcode"); bounds(instruction.capability, UINT16, "capability");
  bounds(instruction.inputA, UINT8, "inputA"); bounds(instruction.inputB, UINT8, "inputB"); bounds(instruction.output, UINT8, "output");
  bounds(flags, UINT8, "flags"); bounds(dataOffset, UINT32, "dataOffset");
  let word = BigInt(instruction.opcode) << 248n;
  word |= BigInt(instruction.capability) << 232n;
  word |= BigInt(instruction.inputA) << 224n;
  word |= BigInt(instruction.inputB) << 216n;
  word |= BigInt(instruction.output) << 208n;
  word |= BigInt(flags) << 200n;
  word |= BigInt(dataOffset) << 168n;
  return `0x${word.toString(16).padStart(64, "0")}`;
}

export function unpackInstruction(word: `0x${string}`): UnpackedFields {
  if (!/^0x[0-9a-fA-F]{64}$/.test(word)) throw new Error("packed instruction must be one bytes32 word");
  const n = BigInt(word);
  const get = (shift: bigint, mask: bigint) => Number((n >> shift) & mask);
  return { instruction: { opcode: get(248n, UINT8), capability: get(232n, UINT16), inputA: get(224n, UINT8), inputB: get(216n, UINT8), output: get(208n, UINT8) }, flags: get(200n, UINT8), dataOffset: get(168n, UINT32) };
}

export function splitPackedData(instructions: Instruction[]): { headers: `0x${string}`[]; data: Instruction["data"][] } {
  let offset = 0;
  const headers = instructions.map((instruction) => {
    const header = packInstruction({ instruction, dataOffset: offset });
    offset += (instruction.data.length - 2) / 2;
    return header;
  });
  return { headers, data: instructions.map((instruction) => instruction.data) };
}

function bounds(value: number, max: bigint, name: string): void {
  if (!Number.isInteger(value) || value < 0 || BigInt(value) > max) throw new Error(`${name} is out of bounds`);
}

export { UNUSED_REGISTER };
