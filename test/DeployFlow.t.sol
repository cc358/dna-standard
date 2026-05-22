// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Deployers} from "v4-core/test/utils/Deployers.sol";
import {PoolSwapTest} from "v4-core/src/test/PoolSwapTest.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {SwapParams, ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {DNAHook} from "../src/DNAHook.sol";

/// @notice Exercises the production deploy path: mine a salt, deploy through the REAL CREATE2
///         factory (so the constructor's msg.sender is the factory — the R1 danger), and prove
///         (a) the full supply still lands on the developer and (b) the mined hook drives a
///         working, taxed pool.
contract DeployFlowTest is Test, Deployers {
    using CurrencyLibrary for Currency;

    uint160 constant FLAGS = uint160(Hooks.AFTER_SWAP_FLAG | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG);

    function _mineAndDeploy(address developer) internal returns (DNAHook hook) {
        bytes memory args = abi.encode(IPoolManager(address(manager)), developer);
        (address mined, bytes32 salt) = HookMiner.find(CREATE2_FACTORY, FLAGS, type(DNAHook).creationCode, args);

        // Deploy through the canonical CREATE2 factory: calldata = salt ++ initcode.
        (bool ok, bytes memory ret) = CREATE2_FACTORY.call(abi.encodePacked(salt, type(DNAHook).creationCode, args));
        assertTrue(ok, "CREATE2 deploy failed");
        address deployed = address(uint160(bytes20(ret)));
        assertEq(deployed, mined, "deployed != mined address");
        hook = DNAHook(mined);
    }

    function test_DeployViaCreate2_MintsToDeveloperNotFactory() public {
        deployFreshManagerAndRouters();
        address developer = makeAddr("developer");

        DNAHook hook = _mineAndDeploy(developer);

        assertGt(address(hook).code.length, 0, "no code at hook");
        // R1 validated under a real CREATE2 deploy (constructor msg.sender == factory):
        assertEq(hook.totalSupply(), 210_000 ether);
        assertEq(hook.balanceOf(developer), 210_000 ether, "supply must go to developer");
        assertEq(hook.balanceOf(CREATE2_FACTORY), 0, "factory must hold nothing");
        assertEq(hook.balanceOf(address(hook)), 0, "hook must hold nothing");
        assertEq(hook.DEVELOPER(), developer);
    }

    function test_DeployedHook_ProducesWorkingTaxedPool() public {
        deployFreshManagerAndRouters();
        address developer = makeAddr("developer");
        DNAHook hook = _mineAndDeploy(developer);

        MockERC20 weth = new MockERC20("Wrapped Ether", "WETH", 18);
        weth.mint(developer, 1_000_000 ether);

        bool dnaIsC0 = address(hook) < address(weth);
        (Currency c0, Currency c1) = dnaIsC0
            ? (Currency.wrap(address(hook)), Currency.wrap(address(weth)))
            : (Currency.wrap(address(weth)), Currency.wrap(address(hook)));
        PoolKey memory key = PoolKey(c0, c1, 3000, 60, IHooks(address(hook)));

        vm.startPrank(developer);
        hook.approve(address(modifyLiquidityRouter), type(uint256).max);
        weth.approve(address(modifyLiquidityRouter), type(uint256).max);
        weth.approve(address(swapRouter), type(uint256).max);

        manager.initialize(key, SQRT_PRICE_1_1);
        modifyLiquidityRouter.modifyLiquidity(
            key,
            ModifyLiquidityParams(TickMath.minUsableTick(60), TickMath.maxUsableTick(60), 50_000 ether, bytes32(0)),
            ""
        );

        // A buy: spend WETH for DNA => 1% fee accrues to the hook as ERC-6909 claims.
        bool zeroForOne = dnaIsC0 ? false : true;
        uint160 limit = zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1;
        swapRouter.swap(
            key,
            SwapParams({zeroForOne: zeroForOne, amountSpecified: -int256(uint256(10 ether)), sqrtPriceLimitX96: limit}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        vm.stopPrank();

        uint256 dnaId = Currency.wrap(address(hook)).toId();
        assertGt(manager.balanceOf(address(hook), dnaId), 0, "deployed hook is not taxing swaps");
    }
}
