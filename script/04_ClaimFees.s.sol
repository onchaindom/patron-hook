// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";

import {BaseScript} from "./base/BaseScript.sol";

import {PatronHook} from "../src/PatronHook.sol";

/// @notice Claims accumulated fees for the beneficiary
contract ClaimFeesScript is BaseScript {
    using PoolIdLibrary for PoolKey;

    function run() external {
        PoolKey memory poolKey = PoolKey({
            currency0: currency0,
            currency1: currency1,
            fee: 0x800000, // DYNAMIC_FEE_FLAG
            tickSpacing: 60,
            hooks: hookContract
        });

        PoolId poolId = poolKey.toId();

        PatronHook hook = PatronHook(address(hookContract));

        vm.startBroadcast();
        // Claim fees for both currencies (permissionless — anyone can call)
        if (hook.accruedFees(hook.beneficiary(poolId), currency0) > 0) {
            hook.claim(poolId, currency0);
        }
        if (hook.accruedFees(hook.beneficiary(poolId), currency1) > 0) {
            hook.claim(poolId, currency1);
        }
        vm.stopBroadcast();
    }
}
