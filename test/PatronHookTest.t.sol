// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {CurrencyLibrary, Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {LiquidityAmounts} from "@uniswap/v4-core/test/utils/LiquidityAmounts.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {Constants} from "@uniswap/v4-core/test/utils/Constants.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {IERC20Minimal} from "@uniswap/v4-core/src/interfaces/external/IERC20Minimal.sol";

import {EasyPosm} from "./utils/libraries/EasyPosm.sol";

import {PatronHook} from "../src/PatronHook.sol";
import {BaseTest} from "./utils/BaseTest.sol";

contract PatronHookTest is BaseTest {
    using EasyPosm for IPositionManager;
    using PoolIdLibrary for PoolKey;
    using CurrencyLibrary for Currency;
    using StateLibrary for IPoolManager;

    Currency currency0;
    Currency currency1;

    PoolKey poolKey;

    PatronHook hook;
    PoolId poolId;

    uint256 tokenId;
    int24 tickLower;
    int24 tickUpper;

    address beneficiaryAddr = address(0xBEEF);
    address patron1 = address(0xA11CE);
    uint24 fee = 3000; // 0.30%

    function setUp() public {
        deployArtifactsAndLabel();
        (currency0, currency1) = deployCurrencyPair();

        // Deploy the hook to an address with the correct flags
        address flags = address(
            uint160(
                Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG
                    | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG
                    | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG
            ) ^ (0x4444 << 144)
        );
        bytes memory constructorArgs = abi.encode(poolManager);
        deployCodeTo("PatronHook.sol:PatronHook", constructorArgs, flags);
        hook = PatronHook(flags);

        // Create pool with dynamic fee
        poolKey = PoolKey(currency0, currency1, LPFeeLibrary.DYNAMIC_FEE_FLAG, 60, IHooks(hook));
        poolId = poolKey.toId();

        // Register pool before initialization
        hook.registerPool(poolKey, beneficiaryAddr, fee);

        poolManager.initialize(poolKey, Constants.SQRT_PRICE_1_1);

        // Provide full-range liquidity
        tickLower = TickMath.minUsableTick(poolKey.tickSpacing);
        tickUpper = TickMath.maxUsableTick(poolKey.tickSpacing);

        uint128 liquidityAmount = 100e18;

        (uint256 amount0Expected, uint256 amount1Expected) = LiquidityAmounts.getAmountsForLiquidity(
            Constants.SQRT_PRICE_1_1,
            TickMath.getSqrtPriceAtTick(tickLower),
            TickMath.getSqrtPriceAtTick(tickUpper),
            liquidityAmount
        );

        bytes memory hookData = abi.encode(patron1);

        (tokenId,) = positionManager.mint(
            poolKey,
            tickLower,
            tickUpper,
            liquidityAmount,
            amount0Expected + 1,
            amount1Expected + 1,
            address(this),
            block.timestamp,
            hookData
        );
    }

    // ─── Registration tests ───────────────────────────────────────────

    function testPoolRegistration() public view {
        assertEq(hook.beneficiary(poolId), beneficiaryAddr);
        assertEq(hook.patronFee(poolId), fee);
    }

    function testDoubleRegistrationReverts() public {
        vm.expectRevert(PatronHook.PoolAlreadyRegistered.selector);
        hook.registerPool(poolKey, address(0x1234), 1000);
    }

    function testInvalidFeeReverts() public {
        // Create a new pool key so it's not already registered
        (Currency c0, Currency c1) = deployCurrencyPair();
        PoolKey memory newKey = PoolKey(c0, c1, LPFeeLibrary.DYNAMIC_FEE_FLAG, 60, IHooks(hook));
        vm.expectRevert(PatronHook.InvalidFee.selector);
        hook.registerPool(newKey, beneficiaryAddr, 1_000_001);
    }

    // ─── Non-dynamic fee pool reverts ─────────────────────────────────

    function testNonDynamicFeePoolReverts() public {
        (Currency c0, Currency c1) = deployCurrencyPair();
        PoolKey memory staticKey = PoolKey(c0, c1, 3000, 60, IHooks(hook));
        // Static fee pool should revert at initialization
        vm.expectRevert();
        poolManager.initialize(staticKey, Constants.SQRT_PRICE_1_1);
    }

    // ─── Swap fee diversion tests ─────────────────────────────────────

    function testSwapDivertsFeesToBeneficiary() public {
        uint256 amountIn = 1e18;

        uint256 beneficiaryBefore0 = hook.accruedFees(beneficiaryAddr, currency0);
        uint256 beneficiaryBefore1 = hook.accruedFees(beneficiaryAddr, currency1);

        // Swap token0 for token1
        swapRouter.swapExactTokensForTokens({
            amountIn: amountIn,
            amountOutMin: 0,
            zeroForOne: true,
            poolKey: poolKey,
            hookData: Constants.ZERO_BYTES,
            receiver: address(this),
            deadline: block.timestamp + 1
        });

        // For zeroForOne swap, fee is taken from token1 (output)
        uint256 beneficiaryAfter1 = hook.accruedFees(beneficiaryAddr, currency1);
        assertGt(beneficiaryAfter1, beneficiaryBefore1, "Beneficiary should have accrued fees in currency1");

        // Token0 fees should not change
        uint256 beneficiaryAfter0 = hook.accruedFees(beneficiaryAddr, currency0);
        assertEq(beneficiaryAfter0, beneficiaryBefore0, "Beneficiary should not accrue fees in currency0");

        // Verify LP fee growth is zero (LPs earn nothing)
        (uint256 feeGrowthGlobal0, uint256 feeGrowthGlobal1) = poolManager.getFeeGrowthGlobals(poolId);
        assertEq(feeGrowthGlobal0, 0, "feeGrowthGlobal0 should be 0");
        assertEq(feeGrowthGlobal1, 0, "feeGrowthGlobal1 should be 0");
    }

    function testMultipleSwapsAccumulateFees() public {
        uint256 amountIn = 1e18;

        // Swap zeroForOne (generates currency1 fees)
        swapRouter.swapExactTokensForTokens({
            amountIn: amountIn,
            amountOutMin: 0,
            zeroForOne: true,
            poolKey: poolKey,
            hookData: Constants.ZERO_BYTES,
            receiver: address(this),
            deadline: block.timestamp + 1
        });

        uint256 fees1AfterFirst = hook.accruedFees(beneficiaryAddr, currency1);
        assertGt(fees1AfterFirst, 0);

        // Swap oneForZero (generates currency0 fees)
        swapRouter.swapExactTokensForTokens({
            amountIn: amountIn,
            amountOutMin: 0,
            zeroForOne: false,
            poolKey: poolKey,
            hookData: Constants.ZERO_BYTES,
            receiver: address(this),
            deadline: block.timestamp + 1
        });

        uint256 fees0 = hook.accruedFees(beneficiaryAddr, currency0);
        assertGt(fees0, 0, "Should have accrued currency0 fees from second swap");

        // More zeroForOne swaps accumulate
        swapRouter.swapExactTokensForTokens({
            amountIn: amountIn,
            amountOutMin: 0,
            zeroForOne: true,
            poolKey: poolKey,
            hookData: Constants.ZERO_BYTES,
            receiver: address(this),
            deadline: block.timestamp + 1
        });

        uint256 fees1AfterThird = hook.accruedFees(beneficiaryAddr, currency1);
        assertGt(fees1AfterThird, fees1AfterFirst, "Fees should accumulate across swaps");
    }

    // ─── Unregistered pool reverts ────────────────────────────────────

    function testSwapRevertsOnUnregisteredPool() public {
        (Currency c0, Currency c1) = deployCurrencyPair();
        PoolKey memory unregKey = PoolKey(c0, c1, LPFeeLibrary.DYNAMIC_FEE_FLAG, 60, IHooks(hook));

        // Register is required for beforeSwap. Skip registration, just initialize.
        // afterInitialize doesn't check registration, only dynamic fee.
        // But beforeSwap will revert.
        // We need to register first to pass afterInitialize, then... actually we need to test
        // that swap reverts, not initialization. Let's create a pool that's initialized but unregistered.
        // afterInitialize only checks dynamic fee, not registration. So we can init without registering.

        poolManager.initialize(unregKey, Constants.SQRT_PRICE_1_1);

        // Add liquidity so we can try to swap
        int24 tl = TickMath.minUsableTick(60);
        int24 tu = TickMath.maxUsableTick(60);
        uint128 liq = 10e18;
        (uint256 a0, uint256 a1) = LiquidityAmounts.getAmountsForLiquidity(
            Constants.SQRT_PRICE_1_1,
            TickMath.getSqrtPriceAtTick(tl),
            TickMath.getSqrtPriceAtTick(tu),
            liq
        );
        positionManager.mint(unregKey, tl, tu, liq, a0 + 1, a1 + 1, address(this), block.timestamp, "");

        vm.expectRevert();
        swapRouter.swapExactTokensForTokens({
            amountIn: 1e18,
            amountOutMin: 0,
            zeroForOne: true,
            poolKey: unregKey,
            hookData: Constants.ZERO_BYTES,
            receiver: address(this),
            deadline: block.timestamp + 1
        });
    }

    // ─── Permissionless claim ─────────────────────────────────────────

    function testClaimTransfersTokensToBeneficiary() public {
        // Generate some fees
        swapRouter.swapExactTokensForTokens({
            amountIn: 1e18,
            amountOutMin: 0,
            zeroForOne: true,
            poolKey: poolKey,
            hookData: Constants.ZERO_BYTES,
            receiver: address(this),
            deadline: block.timestamp + 1
        });

        uint256 accruedAmount = hook.accruedFees(beneficiaryAddr, currency1);
        assertGt(accruedAmount, 0);

        uint256 beneficiaryBalBefore = IERC20Minimal(Currency.unwrap(currency1)).balanceOf(beneficiaryAddr);

        // Anyone can claim (use a random address)
        address claimer = address(0xCAFE);
        vm.prank(claimer);
        hook.claim(poolId, currency1);

        uint256 beneficiaryBalAfter = IERC20Minimal(Currency.unwrap(currency1)).balanceOf(beneficiaryAddr);
        assertEq(beneficiaryBalAfter - beneficiaryBalBefore, accruedAmount, "Beneficiary should receive exact fee amount");
        assertEq(hook.accruedFees(beneficiaryAddr, currency1), 0, "Accrued fees should be zeroed");
    }

    function testClaimRevertsWithNoFees() public {
        vm.expectRevert(PatronHook.NoFeesToClaim.selector);
        hook.claim(poolId, currency1);
    }

    // ─── Multiple pools ───────────────────────────────────────────────

    function testMultiplePoolsDifferentBeneficiaries() public {
        address beneficiary2 = address(0xDEAD);

        (Currency c0, Currency c1) = deployCurrencyPair();
        PoolKey memory key2 = PoolKey(c0, c1, LPFeeLibrary.DYNAMIC_FEE_FLAG, 60, IHooks(hook));
        PoolId id2 = key2.toId();

        hook.registerPool(key2, beneficiary2, 5000); // 0.50% fee
        poolManager.initialize(key2, Constants.SQRT_PRICE_1_1);

        // Add liquidity to pool 2
        int24 tl = TickMath.minUsableTick(60);
        int24 tu = TickMath.maxUsableTick(60);
        uint128 liq = 50e18;
        (uint256 a0, uint256 a1) = LiquidityAmounts.getAmountsForLiquidity(
            Constants.SQRT_PRICE_1_1, TickMath.getSqrtPriceAtTick(tl), TickMath.getSqrtPriceAtTick(tu), liq
        );
        positionManager.mint(key2, tl, tu, liq, a0 + 1, a1 + 1, address(this), block.timestamp, "");

        // Swap in both pools
        swapRouter.swapExactTokensForTokens({
            amountIn: 1e18,
            amountOutMin: 0,
            zeroForOne: true,
            poolKey: poolKey,
            hookData: Constants.ZERO_BYTES,
            receiver: address(this),
            deadline: block.timestamp + 1
        });
        swapRouter.swapExactTokensForTokens({
            amountIn: 1e18,
            amountOutMin: 0,
            zeroForOne: true,
            poolKey: key2,
            hookData: Constants.ZERO_BYTES,
            receiver: address(this),
            deadline: block.timestamp + 1
        });

        // Each beneficiary has fees in their respective pool's currency1
        assertGt(hook.accruedFees(beneficiaryAddr, currency1), 0);
        assertGt(hook.accruedFees(beneficiary2, c1), 0);

        // Verify they're independent
        assertEq(hook.beneficiary(poolId), beneficiaryAddr);
        assertEq(hook.beneficiary(id2), beneficiary2);
    }

    // ─── Patron impact tracking ───────────────────────────────────────

    function testPatronImpactIncrements() public {
        // patron1 was registered during setUp via hookData

        // Swap to generate fees
        swapRouter.swapExactTokensForTokens({
            amountIn: 1e18,
            amountOutMin: 0,
            zeroForOne: true,
            poolKey: poolKey,
            hookData: Constants.ZERO_BYTES,
            receiver: address(this),
            deadline: block.timestamp + 1
        });

        (, uint256 impact1) = hook.getPatronImpact(poolKey, patron1);

        // For zeroForOne swap, fees are in currency1
        assertGt(impact1, 0, "Patron should have impact in currency1");
        // Impact should approximately match accrued fees (rounding from accumulator math)
        uint256 accruedFees1 = hook.accruedFees(beneficiaryAddr, currency1);
        assertApproxEqRel(impact1, accruedFees1, 1e14, "Single patron impact should approx equal total fees");
    }

    // ─── Donate to patrons ────────────────────────────────────────────

    function testDonateToPatrons() public {
        uint256 donateAmount0 = 1e18;
        uint256 donateAmount1 = 1e18;

        // Approve the hook to pull tokens
        IERC20Minimal(Currency.unwrap(currency0)).approve(address(hook), donateAmount0);
        IERC20Minimal(Currency.unwrap(currency1)).approve(address(hook), donateAmount1);

        // Donate (this distributes to in-range LPs via V4's donate)
        hook.donateToPatrons(poolKey, donateAmount0, donateAmount1);

        // After donation, feeGrowthGlobal should increase (LPs receive the donated tokens)
        (uint256 feeGrowthGlobal0, uint256 feeGrowthGlobal1) = poolManager.getFeeGrowthGlobals(poolId);
        assertGt(feeGrowthGlobal0, 0, "feeGrowthGlobal0 should increase after donation");
        assertGt(feeGrowthGlobal1, 0, "feeGrowthGlobal1 should increase after donation");
    }
}
