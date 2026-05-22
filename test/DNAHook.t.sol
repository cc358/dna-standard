// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Deployers} from "v4-core/test/utils/Deployers.sol";
import {PoolSwapTest} from "v4-core/src/test/PoolSwapTest.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {SwapParams, ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

import {DNAHook} from "../src/DNAHook.sol";
import {IDNAHook} from "../src/interfaces/IDNAHook.sol";

contract DNAHookTest is Test, Deployers {
    using CurrencyLibrary for Currency;

    DNAHook hook;
    MockERC20 weth;

    Currency dnaCurrency;
    Currency wethCurrency;
    PoolId poolId;

    bool dnaIsCurrency0;

    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address carol = makeAddr("carol");

    // dev == address(this): the test holds the genesis supply and receives fees.
    function setUp() public {
        deployFreshManagerAndRouters();

        // Deploy DNAHook at an address carrying the BaseHookFee flag bits.
        address flags = address(
            uint160(Hooks.AFTER_SWAP_FLAG | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG) ^ (0x5550 << 144)
        );
        deployCodeTo("DNAHook.sol:DNAHook", abi.encode(IPoolManager(address(manager)), address(this)), flags);
        hook = DNAHook(flags);

        weth = new MockERC20("Wrapped Ether", "WETH", 18);
        weth.mint(address(this), 1_000_000 ether);

        dnaCurrency = Currency.wrap(address(hook));
        wethCurrency = Currency.wrap(address(weth));
        dnaIsCurrency0 = address(hook) < address(weth);
        (currency0, currency1) = dnaIsCurrency0 ? (dnaCurrency, wethCurrency) : (wethCurrency, dnaCurrency);

        // Approvals for routers.
        hook.approve(address(swapRouter), type(uint256).max);
        hook.approve(address(modifyLiquidityRouter), type(uint256).max);
        weth.approve(address(swapRouter), type(uint256).max);
        weth.approve(address(modifyLiquidityRouter), type(uint256).max);

        key = PoolKey(currency0, currency1, 3000, 60, IHooks(address(hook)));
        poolId = key.toId();
        manager.initialize(key, SQRT_PRICE_1_1);

        // Full-range liquidity.
        int24 tickLower = TickMath.minUsableTick(60);
        int24 tickUpper = TickMath.maxUsableTick(60);
        modifyLiquidityRouter.modifyLiquidity(
            key, ModifyLiquidityParams(tickLower, tickUpper, 50_000 ether, bytes32(0)), ZERO_BYTES
        );
    }

    // --- helpers -------------------------------------------------------

    /// @dev Performs an exact-input swap from address(this). `buyDNA` true => spend WETH to receive DNA.
    function _swap(bool buyDNA, uint256 amountIn) internal {
        bool zeroForOne = dnaIsCurrency0 ? !buyDNA : buyDNA; // spend the non-DNA currency when buying
        uint160 limit = zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1;
        swapRouter.swap(
            key,
            SwapParams({zeroForOne: zeroForOne, amountSpecified: -int256(amountIn), sqrtPriceLimitX96: limit}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ZERO_BYTES
        );
    }

    /// @dev Funds `who` with DNA via a pool buy. Bought tokens are NOT染色 (pool-routed),
    ///      so `who` keeps an empty DNA history and contributes [who 100%] as a future sender.
    function _buyTo(address who, uint256 wethIn) internal {
        weth.mint(who, wethIn);
        bool zeroForOne = dnaIsCurrency0 ? false : true; // spend WETH to receive DNA
        uint160 limit = zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1;
        vm.startPrank(who);
        weth.approve(address(swapRouter), type(uint256).max);
        swapRouter.swap(
            key,
            SwapParams({zeroForOne: zeroForOne, amountSpecified: -int256(wethIn), sqrtPriceLimitX96: limit}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ZERO_BYTES
        );
        vm.stopPrank();
    }

    // --- R1: supply minted to developer -------------------------------

    function test_R1_FullSupplyMintedToDeveloper() public view {
        assertEq(hook.totalSupply(), 210_000 ether);
        // address(this) is the developer; after seeding 1000e18-worth of LP it still holds the rest.
        assertGt(hook.balanceOf(address(this)), 0);
        assertEq(hook.DEVELOPER(), address(this));
        // The hook contract itself was never minted any supply.
        assertEq(hook.balanceOf(address(hook)), 0);
    }

    // --- DNA mixing on direct transfers -------------------------------

    function test_DirectTransfer_FirstReceiveIsSelfOfSender() public {
        hook.transfer(alice, 1_000 ether); // dev(this) -> alice
        IDNAHook.DNASegment[] memory dna = hook.getDNA(alice);
        assertEq(dna.length, 1);
        assertEq(dna[0].ancestor, address(this)); // sender's fresh gene = [self 100%]
        assertEq(hook.getDNAPercentage(alice, address(this)), 10000);
    }

    function test_BoughtTokensHaveEmptyDNA() public {
        _buyTo(alice, 2_000 ether);
        assertGt(hook.balanceOf(alice), 1_000 ether, "buy did not yield enough DNA");
        assertEq(hook.totalDNASegments(alice), 0, "pool buy must not stain DNA");
    }

    function test_DirectTransfer_MixesTwoAncestors() public {
        // alice and carol acquire DNA via pool buys => empty DNA, so each contributes [self 100%].
        _buyTo(alice, 2_000 ether);
        _buyTo(carol, 2_000 ether);

        vm.prank(alice);
        hook.transfer(bob, 1_000 ether); // bob (fresh) => [alice 100%]
        vm.prank(carol);
        hook.transfer(bob, 500 ether); // influence = 500/1500 = 3333 bps

        assertEq(hook.getDNAPercentage(bob, alice), 6667);
        assertEq(hook.getDNAPercentage(bob, carol), 3333);
        assertEq(hook.totalDNASegments(bob), 2);
    }

    // --- pool-routed transfers must NOT染色 DNA -----------------------

    function test_PoolAndSwap_DoNotMixDNA() public {
        // Liquidity already added in setUp; a buy and a sell follow.
        _swap(true, 1 ether); // buy DNA with WETH
        _swap(false, 1 ether); // sell DNA for WETH

        // Neither the PoolManager nor the hook accrues DNA segments.
        assertEq(hook.totalDNASegments(address(manager)), 0);
        assertEq(hook.totalDNASegments(address(hook)), 0);
        // The developer (this), who only ever moved tokens through the pool, has no DNA either.
        assertEq(hook.totalDNASegments(address(this)), 0);
    }

    // --- 1% developer tax on swaps ------------------------------------

    function test_Swap_AccruesOnePercentTaxToDeveloper() public {
        uint256 dnaBefore = hook.balanceOf(address(this));
        _swap(true, 10 ether); // buy DNA => fee taken on DNA output
        uint256 netReceived = hook.balanceOf(address(this)) - dnaBefore;

        uint256 dnaId = dnaCurrency.toId();
        uint256 feeClaim = manager.balanceOf(address(hook), dnaId);
        assertGt(feeClaim, 0, "no fee accrued");

        // fee == 1% of gross output; net == 99% of gross => fee ~= net/99.
        assertApproxEqRel(feeClaim, (netReceived + feeClaim) / 100, 0.01e18);

        // Redeem accrued fees to the developer.
        uint256 devBeforeRedeem = hook.balanceOf(address(this));
        Currency[] memory cs = new Currency[](1);
        cs[0] = dnaCurrency;
        hook.handleHookFees(cs);

        assertEq(manager.balanceOf(address(hook), dnaId), 0, "claims not fully redeemed");
        assertEq(hook.balanceOf(address(this)) - devBeforeRedeem, feeClaim, "developer did not receive fee");
    }

    function test_Sell_AccruesWethTaxToDeveloper() public {
        uint256 wethId = wethCurrency.toId();
        _swap(false, 5 ether); // sell DNA => fee taken on WETH output
        uint256 feeClaim = manager.balanceOf(address(hook), wethId);
        assertGt(feeClaim, 0, "no WETH fee accrued on sell");

        uint256 devWethBefore = weth.balanceOf(address(this));
        Currency[] memory cs = new Currency[](1);
        cs[0] = wethCurrency;
        hook.handleHookFees(cs);
        assertEq(weth.balanceOf(address(this)) - devWethBefore, feeClaim);
    }
}
