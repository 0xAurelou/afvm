// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {Script, console2} from "forge-std/Script.sol";
import {AaveV3Adapter} from "../src/adapters/AaveV3Adapter.sol";
import {ERC20TransferAdapter} from "../src/adapters/ERC20TransferAdapter.sol";
import {IAaveV3Pool} from "../src/adapters/IAaveV3Pool.sol";
import {IUniswapV3Router} from "../src/adapters/IUniswapV3Router.sol";
import {UniswapV3Adapter} from "../src/adapters/UniswapV3Adapter.sol";
import {CapabilityIds} from "../src/core/CapabilityIds.sol";
import {CapabilityRegistry} from "../src/core/CapabilityRegistry.sol";
import {Executor} from "../src/core/Executor.sol";
import {CapabilityKind} from "../src/core/Types.sol";
import {AaveV3Inspector} from "../src/inspectors/AaveV3Inspector.sol";
import {ERC20BalanceInspector} from "../src/inspectors/ERC20BalanceInspector.sol";
import {ETHBalanceInspector} from "../src/inspectors/ETHBalanceInspector.sol";

/// @notice Deploys the Financial VM's core and shipped protocol capability surface.
/// @dev No ERC-20 allowance is granted here; custody setup is an explicit post-deployment owner action.
contract Deploy is Script {
    error ChainIdMismatch(uint256 expected, uint256 actual);
    error DependencyHasNoCode(address dependency);
    error DependencyIdentityMismatch(address dependency, bytes4 selector, address expected, address actual);
    error DependencyIdentityQueryFailed(address dependency, bytes4 selector);
    /// @notice The bootstrap broadcaster must be the immutable Registry/Executor owner.
    /// @dev This script cannot configure a Safe or other contract owner from an EOA broadcast:
    /// the registry needs its owner to register capabilities during the same immutable bootstrap.
    error ImmutableOwnerMismatch(address configuredOwner, address deployer);
    error InvalidPrivateKey();
    error ZeroAddress();

    struct DeploymentConfig {
        uint256 deployerPrivateKey;
        address owner;
        uint256 expectedChainId;
        address aaveV3Pool;
        address aaveV3AddressesProvider;
        address uniswapV3Router;
        address uniswapV3Factory;
        address wrappedNativeToken;
    }

    struct Deployment {
        CapabilityRegistry registry;
        Executor executor;
        ERC20TransferAdapter erc20TransferAdapter;
        ERC20BalanceInspector erc20BalanceInspector;
        ETHBalanceInspector ethBalanceInspector;
        AaveV3Adapter aaveV3Adapter;
        AaveV3Inspector aaveV3Inspector;
        UniswapV3Adapter uniswapV3Adapter;
    }

    /// @notice Broadcasts a complete immutable deployment owned by DEPLOYER_PRIVATE_KEY's EOA.
    /// @dev OWNER may be omitted, but if supplied it must equal the derived broadcaster. A Safe
    /// cannot be the owner through this EOA bootstrap; the deployment deliberately reverts instead
    /// of creating a registry whose capability registration cannot complete.
    function run() external returns (Deployment memory deployment) {
        DeploymentConfig memory config = loadConfig();
        validate(config);

        vm.startBroadcast(config.deployerPrivateKey);
        deployment = deploy(config);
        vm.stopBroadcast();

        _log(deployment);
    }

    /// @notice Reads deployment configuration without broadcasting any transaction.
    function loadConfig() public view returns (DeploymentConfig memory config) {
        uint256 deployerPrivateKey = vm.envUint("DEPLOYER_PRIVATE_KEY");
        if (deployerPrivateKey == 0) revert InvalidPrivateKey();

        address deployer = vm.addr(deployerPrivateKey);
        config = DeploymentConfig({
            deployerPrivateKey: deployerPrivateKey,
            owner: vm.envOr("OWNER", deployer),
            expectedChainId: vm.envOr("EXPECTED_CHAIN_ID", block.chainid),
            aaveV3Pool: vm.envAddress("AAVE_V3_POOL"),
            aaveV3AddressesProvider: vm.envAddress("AAVE_V3_ADDRESSES_PROVIDER"),
            uniswapV3Router: vm.envAddress("UNISWAP_V3_ROUTER"),
            uniswapV3Factory: vm.envAddress("UNISWAP_V3_FACTORY"),
            wrappedNativeToken: vm.envAddress("WRAPPED_NATIVE_TOKEN")
        });
    }

    /// @notice Validates immutable deployment choices and external dependencies before broadcast.
    function validate(DeploymentConfig memory config) public view {
        if (config.deployerPrivateKey == 0) revert InvalidPrivateKey();
        address deployer = vm.addr(config.deployerPrivateKey);
        if (
            config.owner == address(0) || config.aaveV3Pool == address(0)
                || config.aaveV3AddressesProvider == address(0) || config.uniswapV3Router == address(0)
                || config.uniswapV3Factory == address(0) || config.wrappedNativeToken == address(0)
        ) {
            revert ZeroAddress();
        }
        if (config.owner != deployer) revert ImmutableOwnerMismatch(config.owner, deployer);
        if (config.expectedChainId != block.chainid) revert ChainIdMismatch(config.expectedChainId, block.chainid);
        _requireCode(config.aaveV3Pool);
        _requireCode(config.aaveV3AddressesProvider);
        _requireCode(config.uniswapV3Router);
        _requireCode(config.uniswapV3Factory);
        _requireCode(config.wrappedNativeToken);
        _requireIdentity(config.aaveV3Pool, IAaveV3Pool.ADDRESSES_PROVIDER.selector, config.aaveV3AddressesProvider);
        _requireIdentity(config.uniswapV3Router, IUniswapV3Router.factory.selector, config.uniswapV3Factory);
        _requireIdentity(config.uniswapV3Router, IUniswapV3Router.WETH9.selector, config.wrappedNativeToken);
    }

    /// @notice Deploys and registers the complete shipped capability set after configuration validation.
    /// @dev Callable independently in a broadcast/test harness; it never approves any ERC-20 token.
    function deploy(DeploymentConfig memory config) public returns (Deployment memory deployment) {
        validate(config);

        deployment.registry = new CapabilityRegistry(config.owner);
        deployment.executor = new Executor(deployment.registry, config.owner);
        deployment.erc20TransferAdapter = new ERC20TransferAdapter();
        deployment.erc20BalanceInspector = new ERC20BalanceInspector();
        deployment.ethBalanceInspector = new ETHBalanceInspector();
        deployment.aaveV3Adapter = new AaveV3Adapter(IAaveV3Pool(config.aaveV3Pool), address(deployment.executor));
        deployment.aaveV3Inspector = new AaveV3Inspector(IAaveV3Pool(config.aaveV3Pool));
        deployment.uniswapV3Adapter =
            new UniswapV3Adapter(IUniswapV3Router(config.uniswapV3Router), address(deployment.executor));

        _registerCapabilities(deployment);
    }

    function _registerCapabilities(Deployment memory deployment) private {
        CapabilityRegistry registry = deployment.registry;
        registry.registerCapability(
            CapabilityIds.ERC20_TRANSFER,
            address(deployment.erc20TransferAdapter),
            ERC20TransferAdapter.execute.selector,
            CapabilityKind.ACTION
        );
        registry.registerCapability(
            CapabilityIds.ERC20_BALANCE,
            address(deployment.erc20BalanceInspector),
            ERC20BalanceInspector.inspect.selector,
            CapabilityKind.INSPECTOR
        );
        registry.registerCapability(
            CapabilityIds.ETH_BALANCE,
            address(deployment.ethBalanceInspector),
            ETHBalanceInspector.inspect.selector,
            CapabilityKind.INSPECTOR
        );
        registry.registerCapability(
            CapabilityIds.AAVE_SUPPLY,
            address(deployment.aaveV3Adapter),
            AaveV3Adapter.supply.selector,
            CapabilityKind.ACTION
        );
        registry.registerCapability(
            CapabilityIds.AAVE_BORROW,
            address(deployment.aaveV3Adapter),
            AaveV3Adapter.borrow.selector,
            CapabilityKind.ACTION
        );
        registry.registerCapability(
            CapabilityIds.AAVE_REPAY,
            address(deployment.aaveV3Adapter),
            AaveV3Adapter.repay.selector,
            CapabilityKind.ACTION
        );
        registry.registerCapability(
            CapabilityIds.AAVE_HEALTH_FACTOR,
            address(deployment.aaveV3Inspector),
            AaveV3Inspector.healthFactor.selector,
            CapabilityKind.INSPECTOR
        );
        registry.registerCapability(
            CapabilityIds.AAVE_TOTAL_COLLATERAL_BASE,
            address(deployment.aaveV3Inspector),
            AaveV3Inspector.totalCollateralBase.selector,
            CapabilityKind.INSPECTOR
        );
        registry.registerCapability(
            CapabilityIds.AAVE_TOTAL_DEBT_BASE,
            address(deployment.aaveV3Inspector),
            AaveV3Inspector.totalDebtBase.selector,
            CapabilityKind.INSPECTOR
        );
        registry.registerCapability(
            CapabilityIds.AAVE_AVAILABLE_BORROWS_BASE,
            address(deployment.aaveV3Inspector),
            AaveV3Inspector.availableBorrowsBase.selector,
            CapabilityKind.INSPECTOR
        );
        registry.registerCapability(
            CapabilityIds.UNISWAP_EXACT_INPUT_SINGLE,
            address(deployment.uniswapV3Adapter),
            UniswapV3Adapter.exactInputSingle.selector,
            CapabilityKind.ACTION
        );
    }

    function _requireCode(address dependency) private view {
        if (dependency.code.length == 0) revert DependencyHasNoCode(dependency);
    }

    function _requireIdentity(address dependency, bytes4 selector, address expected) private view {
        (bool success, bytes memory data) = dependency.staticcall(abi.encodeWithSelector(selector));
        if (!success || data.length != 32) revert DependencyIdentityQueryFailed(dependency, selector);
        address actual = abi.decode(data, (address));
        if (actual != expected) revert DependencyIdentityMismatch(dependency, selector, expected, actual);
    }

    function _log(Deployment memory deployment) private pure {
        console2.log("CapabilityRegistry", address(deployment.registry));
        console2.log("Executor", address(deployment.executor));
        console2.log("ERC20TransferAdapter", address(deployment.erc20TransferAdapter));
        console2.log("ERC20BalanceInspector", address(deployment.erc20BalanceInspector));
        console2.log("ETHBalanceInspector", address(deployment.ethBalanceInspector));
        console2.log("AaveV3Adapter", address(deployment.aaveV3Adapter));
        console2.log("AaveV3Inspector", address(deployment.aaveV3Inspector));
        console2.log("UniswapV3Adapter", address(deployment.uniswapV3Adapter));
    }
}
