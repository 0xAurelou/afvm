// SPDX-License-Identifier: MIT

pragma solidity ^0.8.33;

import {BenchmarkBase} from "./BenchmarkBase.sol";

contract FinancialVmBenchmark is BenchmarkBase {
    function test_benchmarkFinancialVm() public {
        _runFinancialVm();
    }

    function test_reportComparablePayloadAndCodeSizes() public {
        bytes memory rawPayload = abi.encodeCall(rawScenario.execute, ());
        bytes memory weirollPayload = abi.encodeCall(weirollHarness.execute, (_weirollCommands(), new bytes[](0)));
        bytes memory vmPayload = abi.encodeCall(financialVm.execute, (_financialProgram()));

        emit log_named_uint("raw calldata bytes", rawPayload.length);
        emit log_named_uint("weiroll calldata bytes", weirollPayload.length);
        emit log_named_uint("financial VM calldata bytes", vmPayload.length);
        emit log_named_uint("raw executor code bytes", address(rawScenario).code.length);
        emit log_named_uint("weiroll executor code bytes", address(weirollHarness).code.length);
        emit log_named_uint("financial VM executor code bytes", address(financialVm).code.length);
    }
}
