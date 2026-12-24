// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {PackDraw} from "../../src/PackDraw.sol";

/// @notice Exercises PackDraw against Chainlink's live VRF wrapper on Arbitrum One.
/// @dev Skipped unless `ARBITRUM_FORK_URL` is set:
///      ARBITRUM_FORK_URL=<rpc> forge test --match-contract PackDrawArbitrumForkTest -vv
///      The request is real; only Chainlink's off-chain answer is impersonated.
contract PackDrawArbitrumForkTest is Test {
    address internal constant SAFE = 0xD420d1bdCFd89eC47437E6Ca97Bf32373a5C94A9;
    address internal constant OPERATOR = 0x89c2c9fA2711Fef55C55a07fd2A7A3bb81505D53;
    address internal constant VRF_WRAPPER = 0x14632CD5c12eC5875D41350B55e825c54406BaaB;

    function setUp() public {
        string memory url = vm.envOr("ARBITRUM_FORK_URL", string(""));
        if (bytes(url).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(url);
        assertEq(block.chainid, 42161);
        // Arbitrum's gas precompile does not exist in a local EVM; the wrapper only reads L1 fees from it.
        vm.mockCall(address(0x6C), abi.encodeWithSignature("getCurrentTxL1GasFees()"), abi.encode(uint256(0)));
        vm.mockCall(
            address(0x6C),
            abi.encodeWithSignature("getPricesInWei()"),
            abi.encode(uint256(0), uint256(1e9), uint256(0), uint256(0), uint256(0), uint256(0))
        );
        vm.mockCall(address(0x64), abi.encodeWithSignature("arbBlockNumber()"), abi.encode(uint256(530_000_000)));
        vm.mockCall(address(0x64), abi.encodeWithSignature("arbBlockHash(uint256)"), abi.encode(keccak256("block")));
    }

    function testLiveWrapperAcceptsAndAnswersADraw() public {
        PackDraw packs = new PackDraw(SAFE, OPERATOR, VRF_WRAPPER, 5);
        vm.txGasPrice(0.02 gwei);
        uint256 fee = packs.quote(0.02 gwei);
        emit log_named_uint("fee (wei)", fee);
        assertGt(fee, 0);

        vm.deal(OPERATOR, 0.0015 ether);
        vm.prank(OPERATOR);
        uint256 drawId = packs.requestDraw{value: fee * 3}(keccak256("pool"), 6);
        assertEq(OPERATOR.balance, 0.0015 ether - fee);

        uint256[] memory words = new uint256[](1);
        words[0] = 42;
        uint256 requestId = packs.getDraw(drawId).requestId;
        vm.prank(VRF_WRAPPER);
        uint256 before = gasleft();
        packs.rawFulfillRandomWords(requestId, words);
        uint256 used = before - gasleft();
        emit log_named_uint("callback gas", used);
        assertLt(used, 150_000);
        assertEq(packs.getDraw(drawId).seed, 42);
    }
}
