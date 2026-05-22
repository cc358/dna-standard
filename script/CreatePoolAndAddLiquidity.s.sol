// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console} from "forge-std/Script.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {CurrencyLibrary, Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LiquidityAmounts} from "@uniswap/v4-core/test/utils/LiquidityAmounts.sol";

import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {IPoolInitializer_v4} from "@uniswap/v4-periphery/src/interfaces/IPoolInitializer_v4.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {IPermit2} from "permit2/src/interfaces/IPermit2.sol";

import {AddressConstants} from "hookmate/constants/AddressConstants.sol";

/**
 * @notice Initializes the DNA/WETH V4 pool and seeds the initial LP, atomically, via the
 *         canonical PositionManager + Permit2 (read from hookmate AddressConstants by chainid).
 *
 *  Usage (after DeployDNAHook):
 *      DNA_HOOK_ADDRESS=0x... forge script script/CreatePoolAndAddLiquidity.s.sol \
 *          --rpc-url base_sepolia --account <keystore> --broadcast
 *
 *  The broadcaster (msg.sender) must hold the DNA + WETH being supplied and receives the LP position.
 */
contract CreatePoolAndAddLiquidity is Script {
    using CurrencyLibrary for Currency;

    /// @dev WETH on Base & Base Sepolia (OP-stack canonical).
    address constant WETH = 0x4200000000000000000000000000000000000006;

    uint24 constant LP_FEE = 3000; // 0.30%
    int24 constant TICK_SPACING = 60;

    // =====================================================================
    // CONFIGURE BEFORE MAINNET — pending owner decision Q-E (see STATUS.md).
    //   SPEC target: open LP with 2 ETH : 210,000 DNA.
    //   `startingPrice` = sqrtPriceX96 = floor(sqrt(token1/token0) * 2^96) for the SORTED
    //   (DNA, WETH) pair; it MUST match the amounts below or the LP will be one-sided.
    //   Default below is a 1:1 PLACEHOLDER — replace with the real opening price.
    // =====================================================================
    uint160 constant START_PRICE = 79228162514264337593543950336; // 2^96 (1:1) — PLACEHOLDER
    uint256 constant DNA_AMOUNT = 210_000 ether;
    uint256 constant WETH_AMOUNT = 2 ether;

    function run() external {
        address hook = vm.envAddress("DNA_HOOK_ADDRESS");
        require(hook != address(0), "DNA_HOOK_ADDRESS not set");

        IPositionManager posm = IPositionManager(AddressConstants.getPositionManagerAddress(block.chainid));
        IPermit2 permit2 = IPermit2(AddressConstants.getPermit2Address());

        PoolKey memory poolKey = _poolKey(hook);
        bytes[] memory multicallParams = _buildMulticall(poolKey, hook < WETH);

        vm.startBroadcast();
        IERC20(hook).approve(address(permit2), type(uint256).max);
        IERC20(WETH).approve(address(permit2), type(uint256).max);
        permit2.approve(hook, address(posm), type(uint160).max, type(uint48).max);
        permit2.approve(WETH, address(posm), type(uint160).max, type(uint48).max);
        posm.multicall(multicallParams);
        vm.stopBroadcast();

        console.log("Pool initialized + LP seeded. DNA is token0:", hook < WETH);
    }

    function _poolKey(address hook) internal pure returns (PoolKey memory) {
        (Currency c0, Currency c1) = hook < WETH
            ? (Currency.wrap(hook), Currency.wrap(WETH))
            : (Currency.wrap(WETH), Currency.wrap(hook));
        return PoolKey({currency0: c0, currency1: c1, fee: LP_FEE, tickSpacing: TICK_SPACING, hooks: IHooks(hook)});
    }

    function _buildMulticall(PoolKey memory poolKey, bool dnaIsToken0)
        internal
        view
        returns (bytes[] memory multicallParams)
    {
        (uint256 amount0, uint256 amount1) = dnaIsToken0 ? (DNA_AMOUNT, WETH_AMOUNT) : (WETH_AMOUNT, DNA_AMOUNT);

        int24 tickLower = _floorToSpacing(TickMath.getTickAtSqrtPrice(START_PRICE) - 750 * TICK_SPACING);
        int24 tickUpper = _floorToSpacing(TickMath.getTickAtSqrtPrice(START_PRICE) + 750 * TICK_SPACING);
        uint128 liquidity = LiquidityAmounts.getLiquidityForAmounts(
            START_PRICE, TickMath.getSqrtPriceAtTick(tickLower), TickMath.getSqrtPriceAtTick(tickUpper), amount0, amount1
        );

        bytes memory mintData = _mintData(poolKey, tickLower, tickUpper, liquidity, amount0 + 1, amount1 + 1);

        multicallParams = new bytes[](2);
        multicallParams[0] =
            abi.encodeWithSelector(IPoolInitializer_v4.initializePool.selector, poolKey, START_PRICE, bytes(""));
        multicallParams[1] =
            abi.encodeWithSelector(IPositionManager.modifyLiquidities.selector, mintData, block.timestamp + 3600);
    }

    function _mintData(
        PoolKey memory poolKey,
        int24 tickLower,
        int24 tickUpper,
        uint128 liquidity,
        uint256 amount0Max,
        uint256 amount1Max
    ) internal view returns (bytes memory) {
        // MINT_POSITION -> SETTLE_PAIR (pay both tokens) -> SWEEP leftovers of each.
        bytes memory actions = abi.encodePacked(
            uint8(Actions.MINT_POSITION), uint8(Actions.SETTLE_PAIR), uint8(Actions.SWEEP), uint8(Actions.SWEEP)
        );
        bytes[] memory params = new bytes[](4);
        params[0] = abi.encode(poolKey, tickLower, tickUpper, liquidity, amount0Max, amount1Max, msg.sender, bytes(""));
        params[1] = abi.encode(poolKey.currency0, poolKey.currency1);
        params[2] = abi.encode(poolKey.currency0, msg.sender);
        params[3] = abi.encode(poolKey.currency1, msg.sender);
        return abi.encode(actions, params);
    }

    function _floorToSpacing(int24 tick) internal pure returns (int24) {
        // forge-lint: disable-next-line(divide-before-multiply)
        return (tick / TICK_SPACING) * TICK_SPACING;
    }
}
