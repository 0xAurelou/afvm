// SPDX-License-Identifier: MIT

pragma solidity ^0.8.33;

import {BenchmarkBase} from "./BenchmarkBase.sol";

contract WeirollBenchmark is BenchmarkBase {
    function test_benchmarkWeiroll() public {
        _runWeiroll();
    }
}
