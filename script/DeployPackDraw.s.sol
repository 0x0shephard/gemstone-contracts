// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {PackDraw} from "../src/PackDraw.sol";

/// @notice Deploys PackDraw on Arbitrum One: the Safe administers it, the operator seals pools.
/// @dev forge script script/DeployPackDraw.s.sol --rpc-url <arbitrum> --broadcast --slow --skip-simulation
contract DeployPackDraw is Script {
    /// @dev https://docs.chain.link/vrf/v2-5/supported-networks (Arbitrum Mainnet, direct funding)
    address internal constant VRF_WRAPPER = 0x14632CD5c12eC5875D41350B55e825c54406BaaB;
    address internal constant LINK = 0xf97f4df75117a78c1A5a0DBb814Af92458539FB4;
    address internal constant SAFE = 0xD420d1bdCFd89eC47437E6Ca97Bf32373a5C94A9;
    address internal constant OPERATOR = 0x89c2c9fA2711Fef55C55a07fd2A7A3bb81505D53;

    /// @dev About five seconds of Arbitrum blocks.
    uint16 internal constant CONFIRMATIONS = 20;

    function run() external returns (PackDraw packs) {
        require(block.chainid == 42161, "DeployPackDraw: Arbitrum One only");
        require(VRF_WRAPPER.code.length > 0, "DeployPackDraw: no VRF wrapper");

        vm.startBroadcast(vm.envUint("PRIVATE_KEY"));
        packs = new PackDraw(SAFE, OPERATOR, VRF_WRAPPER, CONFIRMATIONS);
        vm.stopBroadcast();

        require(address(packs.getLinkToken()) == LINK, "DeployPackDraw: unexpected wrapper");
        require(packs.hasRole(packs.DEFAULT_ADMIN_ROLE(), SAFE), "DeployPackDraw: admin");
        require(packs.hasRole(packs.SEALER_ROLE(), OPERATOR), "DeployPackDraw: sealer");

        console2.log("PACK_DRAW_ADDRESS", address(packs));
        console2.log("block", block.number);
    }
}
