// SPDX-License-Identifier: MIT

pragma solidity ^0.8.33;

import {BenchmarkBase} from "./BenchmarkBase.sol";

contract RawSolidityBenchmark is BenchmarkBase {
    function test_benchmarkRawSolidity() public {
        _runRaw();
    }
}
