// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {Test} from "forge-std/Test.sol";
import {AaveV3Adapter} from "../../src/adapters/AaveV3Adapter.sol";
import {ERC20TransferAdapter} from "../../src/adapters/ERC20TransferAdapter.sol";
import {UniswapV3Adapter} from "../../src/adapters/UniswapV3Adapter.sol";
import {IUniswapV3Router} from "../../src/adapters/IUniswapV3Router.sol";
import {CapabilityIds} from "../../src/core/CapabilityIds.sol";
import {CapabilityRegistry} from "../../src/core/CapabilityRegistry.sol";
import {Capability, CapabilityKind, Instruction, Opcode, Program} from "../../src/core/Types.sol";
import {Unauthorized, ZeroAddress} from "../../src/core/Errors.sol";
import {AaveV3Inspector} from "../../src/inspectors/AaveV3Inspector.sol";
import {ERC20BalanceInspector} from "../../src/inspectors/ERC20BalanceInspector.sol";
import {ETHBalanceInspector} from "../../src/inspectors/ETHBalanceInspector.sol";
import {MockAaveV3Pool} from "../../src/mocks/MockAaveV3Pool.sol";
import {MockERC20} from "../../src/mocks/MockERC20.sol";
import {MockUniswapV3Router} from "../../src/mocks/MockUniswapV3Router.sol";
import {Deploy} from "../../script/Deploy.s.sol";

/// @notice Deployment-script acceptance tests using only deterministic local protocol fixtures.
contract DeployTest is Test {
    // Standard first Anvil account. It is public test material, never a production credential.
    uint256 internal constant ANVIL_TEST_PRIVATE_KEY =
        0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;

    Deploy internal deployScript;
    MockAaveV3Pool internal pool;
    MockUniswapV3Router internal router;
    address internal owner;

    function setUp() public {
        deployScript = new Deploy();
        pool = new MockAaveV3Pool();
        router = new MockUniswapV3Router(1e18);
        owner = vm.addr(ANVIL_TEST_PRIVATE_KEY);
        _setValidEnvironment();
    }

    function testRunDeploysExactWiringAndCapabilityMatrix() public {
        Deploy.Deployment memory deployment = deployScript.run();

        assertEq(deployment.registry.owner(), owner);
        assertEq(deployment.executor.owner(), owner);
        assertEq(address(deployment.executor.registry()), address(deployment.registry));
        assertEq(address(deployment.aaveV3Adapter.pool()), address(pool));
        assertEq(deployment.aaveV3Adapter.executor(), address(deployment.executor));
        assertEq(address(deployment.aaveV3Inspector.pool()), address(pool));
        assertEq(address(deployment.uniswapV3Adapter.router()), address(router));
        assertEq(deployment.uniswapV3Adapter.executor(), address(deployment.executor));

        _assertCapability(
            deployment.registry,
            CapabilityIds.ERC20_TRANSFER,
            address(deployment.erc20TransferAdapter),
            ERC20TransferAdapter.execute.selector,
            CapabilityKind.ACTION
        );
        _assertCapability(
            deployment.registry,
            CapabilityIds.ERC20_BALANCE,
            address(deployment.erc20BalanceInspector),
            ERC20BalanceInspector.inspect.selector,
            CapabilityKind.INSPECTOR
        );
        _assertCapability(
            deployment.registry,
            CapabilityIds.ETH_BALANCE,
            address(deployment.ethBalanceInspector),
            ETHBalanceInspector.inspect.selector,
            CapabilityKind.INSPECTOR
        );
        _assertCapability(
            deployment.registry,
            CapabilityIds.AAVE_SUPPLY,
            address(deployment.aaveV3Adapter),
            AaveV3Adapter.supply.selector,
            CapabilityKind.ACTION
        );
        _assertCapability(
            deployment.registry,
            CapabilityIds.AAVE_BORROW,
            address(deployment.aaveV3Adapter),
            AaveV3Adapter.borrow.selector,
            CapabilityKind.ACTION
        );
        _assertCapability(
            deployment.registry,
            CapabilityIds.AAVE_REPAY,
            address(deployment.aaveV3Adapter),
            AaveV3Adapter.repay.selector,
            CapabilityKind.ACTION
        );
        _assertCapability(
            deployment.registry,
            CapabilityIds.AAVE_HEALTH_FACTOR,
            address(deployment.aaveV3Inspector),
            AaveV3Inspector.healthFactor.selector,
            CapabilityKind.INSPECTOR
        );
        _assertCapability(
            deployment.registry,
            CapabilityIds.AAVE_TOTAL_COLLATERAL_BASE,
            address(deployment.aaveV3Inspector),
            AaveV3Inspector.totalCollateralBase.selector,
            CapabilityKind.INSPECTOR
        );
        _assertCapability(
            deployment.registry,
            CapabilityIds.AAVE_TOTAL_DEBT_BASE,
            address(deployment.aaveV3Inspector),
            AaveV3Inspector.totalDebtBase.selector,
            CapabilityKind.INSPECTOR
        );
        _assertCapability(
            deployment.registry,
            CapabilityIds.AAVE_AVAILABLE_BORROWS_BASE,
            address(deployment.aaveV3Inspector),
            AaveV3Inspector.availableBorrowsBase.selector,
            CapabilityKind.INSPECTOR
        );
        _assertCapability(
            deployment.registry,
            CapabilityIds.UNISWAP_EXACT_INPUT_SINGLE,
            address(deployment.uniswapV3Adapter),
            UniswapV3Adapter.exactInputSingle.selector,
            CapabilityKind.ACTION
        );

        uint16[8] memory unregistered = [uint16(0), 2, 9, 12, 99, 103, 114, 201];
        for (uint256 i; i < unregistered.length; ++i) {
            Capability memory capability = deployment.registry.getCapability(unregistered[i]);
            assertEq(capability.adapter, address(0), "unexpected capability registered");
            assertEq(capability.selector, bytes4(0), "unexpected selector registered");
            assertFalse(capability.enabled, "unexpected capability enabled");
        }
    }

    function testRunDoesNotCreateAllowancesOrCustodiedState() public {
        Deploy.Deployment memory deployment = deployScript.run();
        MockERC20 token = new MockERC20("Test", "TST", 18);

        assertEq(token.allowance(address(deployment.executor), address(deployment.aaveV3Adapter)), 0);
        assertEq(token.allowance(address(deployment.executor), address(deployment.uniswapV3Adapter)), 0);
        assertEq(token.balanceOf(address(deployment.executor)), 0);
        assertEq(token.balanceOf(address(deployment.aaveV3Adapter)), 0);
        assertEq(token.balanceOf(address(deployment.uniswapV3Adapter)), 0);
        assertEq(address(deployment.executor).balance, 0);
    }

    function testValidateRejectsImmutableOwnerMismatch() public {
        Deploy.DeploymentConfig memory config = _validConfig();
        config.owner = address(0xBEEF);
        vm.expectRevert(abi.encodeWithSelector(Deploy.ImmutableOwnerMismatch.selector, config.owner, owner));
        deployScript.validate(config);
    }

    function testValidateRejectsChainMismatch() public {
        Deploy.DeploymentConfig memory config = _validConfig();
        config.expectedChainId = block.chainid + 1;
        vm.expectRevert(abi.encodeWithSelector(Deploy.ChainIdMismatch.selector, config.expectedChainId, block.chainid));
        deployScript.validate(config);
    }

    function testValidateRejectsInvalidPrivateKeyAndZeroOwner() public {
        Deploy.DeploymentConfig memory config = _validConfig();
        config.deployerPrivateKey = 0;
        vm.expectRevert(Deploy.InvalidPrivateKey.selector);
        deployScript.validate(config);

        config = _validConfig();
        config.owner = address(0);
        vm.expectRevert(ZeroAddress.selector);
        deployScript.validate(config);
    }

    function testValidateRejectsZeroAndNoCodeDependencies() public {
        Deploy.DeploymentConfig memory config = _validConfig();
        config.aaveV3Pool = address(0);
        vm.expectRevert(ZeroAddress.selector);
        deployScript.validate(config);

        config = _validConfig();
        config.uniswapV3Router = address(0xBEEF);
        vm.expectRevert(abi.encodeWithSelector(Deploy.DependencyHasNoCode.selector, address(0xBEEF)));
        deployScript.validate(config);
    }

    function testValidateRejectsWrongProtocolIdentity() public {
        Deploy.DeploymentConfig memory config = _validConfig();
        config.uniswapV3Factory = address(pool);
        vm.expectRevert(
            abi.encodeWithSelector(
                Deploy.DependencyIdentityMismatch.selector,
                address(router),
                IUniswapV3Router.factory.selector,
                address(pool),
                address(router)
            )
        );
        deployScript.validate(config);

        config = _validConfig();
        config.uniswapV3Router = address(pool);
        config.uniswapV3Factory = address(pool);
        config.wrappedNativeToken = address(pool);
        vm.expectRevert(
            abi.encodeWithSelector(
                Deploy.DependencyIdentityQueryFailed.selector, address(pool), IUniswapV3Router.factory.selector
            )
        );
        deployScript.validate(config);
    }

    function testWrongOwnerCannotAdministerOrExecuteDeployment() public {
        Deploy.Deployment memory deployment = deployScript.run();
        address attacker = address(0xBAD);
        vm.startPrank(attacker);
        vm.expectRevert(abi.encodeWithSelector(Unauthorized.selector, attacker));
        deployment.registry.setCapabilityEnabled(CapabilityIds.AAVE_SUPPLY, false);

        Instruction[] memory instructions = new Instruction[](1);
        instructions[0] = Instruction({
            opcode: Opcode.LOAD_CONST,
            inputA: 0,
            inputB: 0,
            output: 0,
            capability: 0,
            data: abi.encode(bytes32(uint256(1)))
        });
        vm.expectRevert(abi.encodeWithSelector(Unauthorized.selector, attacker));
        deployment.executor.execute(Program({instructions: instructions}));
        vm.stopPrank();
    }

    function _setValidEnvironment() internal {
        vm.setEnv("DEPLOYER_PRIVATE_KEY", vm.toString(ANVIL_TEST_PRIVATE_KEY));
        vm.setEnv("OWNER", vm.toString(owner));
        vm.setEnv("EXPECTED_CHAIN_ID", vm.toString(block.chainid));
        vm.setEnv("AAVE_V3_POOL", vm.toString(address(pool)));
        vm.setEnv("AAVE_V3_ADDRESSES_PROVIDER", vm.toString(address(pool)));
        vm.setEnv("UNISWAP_V3_ROUTER", vm.toString(address(router)));
        vm.setEnv("UNISWAP_V3_FACTORY", vm.toString(address(router)));
        vm.setEnv("WRAPPED_NATIVE_TOKEN", vm.toString(address(router)));
    }

    function _validConfig() internal view returns (Deploy.DeploymentConfig memory config) {
        config = Deploy.DeploymentConfig({
            deployerPrivateKey: ANVIL_TEST_PRIVATE_KEY,
            owner: owner,
            expectedChainId: block.chainid,
            aaveV3Pool: address(pool),
            aaveV3AddressesProvider: address(pool),
            uniswapV3Router: address(router),
            uniswapV3Factory: address(router),
            wrappedNativeToken: address(router)
        });
    }

    function _assertCapability(
        CapabilityRegistry registry,
        uint16 id,
        address adapter,
        bytes4 selector,
        CapabilityKind kind
    ) internal view {
        Capability memory capability = registry.getCapability(id);
        assertEq(capability.adapter, adapter, "adapter mismatch");
        assertEq(capability.selector, selector, "selector mismatch");
        assertEq(uint8(capability.kind), uint8(kind), "kind mismatch");
        assertTrue(capability.enabled, "capability must be enabled");
    }
}
