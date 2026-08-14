// SPDX-License-Identifier: MIT

pragma solidity ^0.8.33;

enum Opcode {
    EXEC,
    INSPECT,
    LOAD_CONST,

    ADD,
    SUB,
    MUL,
    DIV,

    ASSERT_EQ,
    ASSERT_GTE,
    ASSERT_LTE
}

struct Program {
    Instruction[] instructions;
}

struct Instruction {
    Opcode opcode;
    uint8 inputA;
    uint8 inputB;
    uint8 output;
    uint16 capability;
    bytes data;
}

/// @notice A named external operation that programs are allowed to invoke.
enum CapabilityKind {
    ACTION,
    INSPECTOR
}

struct Capability {
    address adapter;
    bytes4 selector;
    CapabilityKind kind;
    bool enabled;
}

/// @dev Replaces the 32-byte ABI word at `offset` in an adapter's params with a register value.
struct DataBinding {
    uint16 offset;
    uint8 registerIndex;
}

/// @notice Ephemeral execution state. Executors never persist this between programs.
struct VMState {
    bytes32[16] registers;
}
