// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console} from "forge-std/Script.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {AddressConstants} from "hookmate/constants/AddressConstants.sol";

import {DNAHook} from "../src/DNAHook.sol";

/**
 * @notice Mines a CREATE2 salt so the DNAHook lands on an address carrying the
 *         BaseHookFee permission bits (afterSwap + afterSwapReturnDelta), then deploys it.
 *
 * @dev Foundry routes salted `new` through the canonical CREATE2 factory during broadcast,
 *      so msg.sender in the constructor is the factory — NOT the deployer EOA. DNAHook mints
 *      the full supply to the `_developer` argument (never msg.sender), which is what makes
 *      this safe (risk R1). The full supply lands on DEV_ADDRESS, ready to seed the LP.
 *
 *  Usage:
 *      DEV_ADDRESS=0x... forge script script/DeployDNAHook.s.sol \
 *          --rpc-url base_sepolia --account <keystore> --broadcast --verify
 */
contract DeployDNAHook is Script {
    function run() external returns (DNAHook hook) {
        address poolManager = AddressConstants.getPoolManagerAddress(block.chainid);
        address developer = vm.envAddress("DEV_ADDRESS");
        require(poolManager != address(0), "no PoolManager for this chain");
        require(developer != address(0), "DEV_ADDRESS not set");

        uint160 flags = uint160(Hooks.AFTER_SWAP_FLAG | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG);
        bytes memory constructorArgs = abi.encode(IPoolManager(poolManager), developer);

        (address hookAddress, bytes32 salt) =
            HookMiner.find(CREATE2_FACTORY, flags, type(DNAHook).creationCode, constructorArgs);

        console.log("chainid    :", block.chainid);
        console.log("PoolManager:", poolManager);
        console.log("Developer  :", developer);
        console.log("Mined hook :", hookAddress);
        console.logBytes32(salt);

        vm.startBroadcast();
        hook = new DNAHook{salt: salt}(IPoolManager(poolManager), developer);
        vm.stopBroadcast();

        require(address(hook) == hookAddress, "DeployDNAHook: address mismatch");
        console.log("Deployed   :", address(hook));
    }
}
