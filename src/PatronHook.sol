// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/src/base/BaseHook.sol";

import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager, SwapParams, ModifyLiquidityParams} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {Currency, CurrencyLibrary} from "@uniswap/v4-core/src/types/Currency.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {IERC20Minimal} from "@uniswap/v4-core/src/interfaces/external/IERC20Minimal.sol";

contract PatronHook is BaseHook, IUnlockCallback {
    using PoolIdLibrary for PoolKey;
    using CurrencyLibrary for Currency;

    // ─── Events ───────────────────────────────────────────────────────
    event PoolRegistered(PoolId indexed poolId, address indexed beneficiary, uint24 fee);
    event PatronFeesCollected(PoolId indexed poolId, address indexed beneficiary, Currency currency, uint256 amount);
    event FeesClaimed(address indexed beneficiary, Currency currency, uint256 amount);
    event DonatedToPatrons(PoolId indexed poolId, address indexed donor, uint256 amount0, uint256 amount1);

    // ─── Errors ───────────────────────────────────────────────────────
    error PoolAlreadyRegistered();
    error PoolNotRegistered();
    error InvalidFee();
    error MustUseDynamicFee();
    error NoFeesToClaim();
    error OnlyPoolManager();
    error NoDonationAmount();

    // ─── Patron impact tracking ───────────────────────────────────────
    struct PatronPosition {
        uint128 liquidity;
        uint256 feePerLiquiditySnapshot0;
        uint256 feePerLiquiditySnapshot1;
        uint256 earnedImpact0;
        uint256 earnedImpact1;
    }

    uint256 internal constant PRECISION = 1e18;

    // ─── State ────────────────────────────────────────────────────────
    mapping(PoolId => address) public beneficiary;
    mapping(PoolId => uint24) public patronFee;

    mapping(address => mapping(Currency => uint256)) public accruedFees;

    mapping(PoolId => mapping(Currency => uint256)) public feePerLiquidityUnit;
    mapping(PoolId => mapping(address => PatronPosition)) public patronPositions;
    mapping(PoolId => uint128) public totalPatronLiquidity;

    constructor(IPoolManager _poolManager) BaseHook(_poolManager) {}

    // ─── Hook permissions ─────────────────────────────────────────────
    function getHookPermissions() public pure override returns (Hooks.Permissions memory) {
        return Hooks.Permissions({
            beforeInitialize: false,
            afterInitialize: true,
            beforeAddLiquidity: true,
            afterAddLiquidity: false,
            beforeRemoveLiquidity: true,
            afterRemoveLiquidity: false,
            beforeSwap: true,
            afterSwap: true,
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: false,
            afterSwapReturnDelta: true,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: false
        });
    }

    // ─── Pool registration ────────────────────────────────────────────
    function registerPool(PoolKey calldata key, address _beneficiary, uint24 _fee) external {
        PoolId id = key.toId();
        if (beneficiary[id] != address(0)) revert PoolAlreadyRegistered();
        if (_fee > 1_000_000) revert InvalidFee();

        beneficiary[id] = _beneficiary;
        patronFee[id] = _fee;

        emit PoolRegistered(id, _beneficiary, _fee);
    }

    // ─── Hook callbacks ───────────────────────────────────────────────

    function _afterInitialize(address, PoolKey calldata key, uint160, int24)
        internal
        pure
        override
        returns (bytes4)
    {
        if (!LPFeeLibrary.isDynamicFee(key.fee)) revert MustUseDynamicFee();
        return BaseHook.afterInitialize.selector;
    }

    function _beforeSwap(address, PoolKey calldata key, SwapParams calldata, bytes calldata)
        internal
        view
        override
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        PoolId id = key.toId();
        if (beneficiary[id] == address(0)) revert PoolNotRegistered();

        // Override LP fee to 0 — LPs earn nothing through the normal mechanism
        return (BaseHook.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, LPFeeLibrary.OVERRIDE_FEE_FLAG);
    }

    function _afterSwap(address, PoolKey calldata key, SwapParams calldata params, BalanceDelta delta, bytes calldata)
        internal
        override
        returns (bytes4, int128)
    {
        PoolId id = key.toId();

        int128 outputAmount = params.zeroForOne ? delta.amount1() : delta.amount0();
        if (outputAmount <= 0) return (BaseHook.afterSwap.selector, 0);

        uint256 feeAmount = uint256(uint128(outputAmount)) * patronFee[id] / 1_000_000;
        if (feeAmount == 0) return (BaseHook.afterSwap.selector, 0);

        Currency feeCurrency = params.zeroForOne ? key.currency1 : key.currency0;

        _collectFee(id, feeCurrency, feeAmount);

        return (BaseHook.afterSwap.selector, int128(uint128(feeAmount)));
    }

    function _collectFee(PoolId id, Currency feeCurrency, uint256 feeAmount) internal {
        // Mint ERC-6909 claims to the hook (settles our positive delta)
        poolManager.mint(address(this), feeCurrency.toId(), feeAmount);

        address _beneficiary = beneficiary[id];
        accruedFees[_beneficiary][feeCurrency] += feeAmount;

        // Update patron impact accumulator
        uint128 totalLiq = totalPatronLiquidity[id];
        if (totalLiq > 0) {
            feePerLiquidityUnit[id][feeCurrency] += feeAmount * PRECISION / totalLiq;
        }

        emit PatronFeesCollected(id, _beneficiary, feeCurrency, feeAmount);
    }

    function _beforeAddLiquidity(
        address,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        bytes calldata hookData
    ) internal override returns (bytes4) {
        if (hookData.length >= 32) {
            address patron = abi.decode(hookData, (address));
            PoolId id = key.toId();

            _settlePatronImpact(id, patron, key.currency0, key.currency1);

            uint128 liqDelta = uint128(int128(params.liquidityDelta));
            patronPositions[id][patron].liquidity += liqDelta;
            totalPatronLiquidity[id] += liqDelta;
        }
        return BaseHook.beforeAddLiquidity.selector;
    }

    function _beforeRemoveLiquidity(
        address,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        bytes calldata hookData
    ) internal override returns (bytes4) {
        if (hookData.length >= 32) {
            address patron = abi.decode(hookData, (address));
            PoolId id = key.toId();

            _settlePatronImpact(id, patron, key.currency0, key.currency1);

            uint128 liqDelta = uint128(int128(-params.liquidityDelta));
            patronPositions[id][patron].liquidity -= liqDelta;
            totalPatronLiquidity[id] -= liqDelta;
        }
        return BaseHook.beforeRemoveLiquidity.selector;
    }

    // ─── Patron impact ────────────────────────────────────────────────

    function _settlePatronImpact(PoolId id, address patron, Currency currency0, Currency currency1) internal {
        PatronPosition storage pos = patronPositions[id][patron];

        uint256 global0 = feePerLiquidityUnit[id][currency0];
        uint256 global1 = feePerLiquidityUnit[id][currency1];

        if (pos.liquidity > 0) {
            pos.earnedImpact0 += pos.liquidity * (global0 - pos.feePerLiquiditySnapshot0) / PRECISION;
            pos.earnedImpact1 += pos.liquidity * (global1 - pos.feePerLiquiditySnapshot1) / PRECISION;
        }

        pos.feePerLiquiditySnapshot0 = global0;
        pos.feePerLiquiditySnapshot1 = global1;
    }

    function getPatronImpact(PoolKey calldata key, address patron)
        external
        view
        returns (uint256 impact0, uint256 impact1)
    {
        PoolId id = key.toId();
        PatronPosition storage pos = patronPositions[id][patron];

        uint256 global0 = feePerLiquidityUnit[id][key.currency0];
        uint256 global1 = feePerLiquidityUnit[id][key.currency1];

        impact0 = pos.earnedImpact0;
        impact1 = pos.earnedImpact1;

        if (pos.liquidity > 0) {
            impact0 += pos.liquidity * (global0 - pos.feePerLiquiditySnapshot0) / PRECISION;
            impact1 += pos.liquidity * (global1 - pos.feePerLiquiditySnapshot1) / PRECISION;
        }
    }

    // ─── Permissionless claim ─────────────────────────────────────────

    function claim(PoolId poolId, Currency currency) external {
        address _beneficiary = beneficiary[poolId];
        if (_beneficiary == address(0)) revert PoolNotRegistered();

        uint256 amount = accruedFees[_beneficiary][currency];
        if (amount == 0) revert NoFeesToClaim();

        // Checks-effects-interactions: zero before external call
        accruedFees[_beneficiary][currency] = 0;

        poolManager.unlock(abi.encode(uint8(0), _beneficiary, currency, amount));

        emit FeesClaimed(_beneficiary, currency, amount);
    }

    // ─── Donate to patrons ────────────────────────────────────────────

    function donateToPatrons(PoolKey calldata key, uint256 amount0, uint256 amount1) external {
        if (amount0 == 0 && amount1 == 0) revert NoDonationAmount();

        // Pull tokens from caller to this contract
        if (amount0 > 0) {
            IERC20Minimal(Currency.unwrap(key.currency0)).transferFrom(msg.sender, address(this), amount0);
        }
        if (amount1 > 0) {
            IERC20Minimal(Currency.unwrap(key.currency1)).transferFrom(msg.sender, address(this), amount1);
        }

        poolManager.unlock(abi.encode(uint8(1), key, amount0, amount1, msg.sender));
    }

    // ─── Unlock callback ──────────────────────────────────────────────

    function unlockCallback(bytes calldata data) external override returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert OnlyPoolManager();

        uint8 action = abi.decode(data, (uint8));

        if (action == 0) {
            _handleClaim(data);
        } else {
            _handleDonate(data);
        }

        return "";
    }

    function _handleClaim(bytes calldata data) internal {
        (, address _beneficiary, Currency currency, uint256 amount) =
            abi.decode(data, (uint8, address, Currency, uint256));

        // Burn ERC-6909 claims (creates positive delta: PM owes hook)
        poolManager.burn(address(this), currency.toId(), amount);
        // Take tokens to beneficiary (consumes positive delta)
        poolManager.take(currency, _beneficiary, amount);
    }

    function _handleDonate(bytes calldata data) internal {
        (, PoolKey memory key, uint256 amount0, uint256 amount1, address donor) =
            abi.decode(data, (uint8, PoolKey, uint256, uint256, address));

        // Donate to pool (creates negative delta: hook owes PM)
        poolManager.donate(key, amount0, amount1, "");

        // Settle by transferring tokens to PM
        if (amount0 > 0) {
            poolManager.sync(key.currency0);
            IERC20Minimal(Currency.unwrap(key.currency0)).transfer(address(poolManager), amount0);
            poolManager.settle();
        }
        if (amount1 > 0) {
            poolManager.sync(key.currency1);
            IERC20Minimal(Currency.unwrap(key.currency1)).transfer(address(poolManager), amount1);
            poolManager.settle();
        }

        emit DonatedToPatrons(key.toId(), donor, amount0, amount1);
    }
}
