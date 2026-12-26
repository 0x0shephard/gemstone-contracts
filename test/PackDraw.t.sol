// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {
    VRFV2PlusWrapperConsumerBase
} from "chainlink-brownie-contracts/contracts/src/v0.8/vrf/dev/VRFV2PlusWrapperConsumerBase.sol";
import {PackDraw} from "../src/PackDraw.sol";
import {MockVRFV2PlusWrapper} from "./mocks/MockVRFV2PlusWrapper.sol";

contract PackDrawTest is Test {
    event DrawRequested(
        uint256 indexed drawId, bytes32 indexed commitment, uint256 requestId, uint16 packCount, address sealer
    );
    event DrawFulfilled(uint256 indexed drawId, bytes32 indexed commitment, uint256 seed);

    address internal admin = makeAddr("admin");
    address internal sealer = makeAddr("sealer");
    MockVRFV2PlusWrapper internal wrapper;
    PackDraw internal packs;
    uint256 internal price;

    bytes32 internal constant COMMITMENT = keccak256("pool one");

    function setUp() public {
        wrapper = new MockVRFV2PlusWrapper();
        packs = new PackDraw(admin, sealer, address(wrapper), 5);
        price = wrapper.PRICE();
        vm.deal(sealer, 1 ether);
    }

    function _request(bytes32 commitment, uint16 count) private returns (uint256) {
        vm.prank(sealer);
        return packs.requestDraw{value: price}(commitment, count);
    }

    function testDrawIsRecordedAndFulfilledOnce() public {
        vm.expectEmit(address(packs));
        emit DrawRequested(1, COMMITMENT, 1, 10, sealer);
        uint256 drawId = _request(COMMITMENT, 10);
        assertEq(drawId, 1);
        assertEq(packs.drawIdOf(COMMITMENT), 1);
        assertEq(wrapper.lastConfirmations(), 5);

        PackDraw.Draw memory draw = packs.getDraw(1);
        assertEq(draw.commitment, COMMITMENT);
        assertEq(draw.packCount, 10);
        assertEq(draw.sealer, sealer);
        assertEq(draw.fulfilledAt, 0);

        vm.expectEmit(address(packs));
        emit DrawFulfilled(1, COMMITMENT, 777);
        wrapper.fulfill(1, 777);
        assertEq(packs.getDraw(1).seed, 777);
        assertEq(packs.getDraw(1).fulfilledAt, block.timestamp);

        // A second answer cannot change the first.
        wrapper.fulfill(1, 888);
        assertEq(packs.getDraw(1).seed, 777);
    }

    function testZeroIsAValidSeed() public {
        _request(COMMITMENT, 2);
        wrapper.fulfill(1, 0);
        assertGt(packs.getDraw(1).fulfilledAt, 0);
        wrapper.fulfill(1, 9);
        assertEq(packs.getDraw(1).seed, 0);
    }

    function testAPoolCannotBeRedrawn() public {
        _request(COMMITMENT, 10);
        vm.expectRevert(abi.encodeWithSelector(PackDraw.AlreadyDrawn.selector, 1));
        _request(COMMITMENT, 10);
        wrapper.fulfill(1, 1);
        vm.expectRevert(abi.encodeWithSelector(PackDraw.AlreadyDrawn.selector, 1));
        _request(COMMITMENT, 10);
    }

    function testOnlySealerMayRequest() public {
        bytes32 role = packs.SEALER_ROLE();
        vm.deal(admin, 1 ether);
        vm.expectRevert(abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, admin, role));
        vm.prank(admin);
        packs.requestDraw{value: price}(COMMITMENT, 10);

        vm.prank(admin);
        packs.revokeRole(role, sealer);
        vm.expectRevert(abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, sealer, role));
        vm.prank(sealer);
        packs.requestDraw{value: price}(COMMITMENT, 10);
    }

    function testOnlyTheWrapperMayAnswer() public {
        _request(COMMITMENT, 10);
        uint256[] memory words = new uint256[](1);
        words[0] = 1;
        vm.expectRevert(
            abi.encodeWithSelector(
                VRFV2PlusWrapperConsumerBase.OnlyVRFWrapperCanFulfill.selector, sealer, address(wrapper)
            )
        );
        vm.prank(sealer);
        packs.rawFulfillRandomWords(1, words);
    }

    function testUnknownOrEmptyAnswersAreIgnored() public {
        _request(COMMITMENT, 10);
        uint256[] memory words = new uint256[](1);
        vm.startPrank(address(wrapper));
        packs.rawFulfillRandomWords(99, words);
        packs.rawFulfillRandomWords(1, new uint256[](0));
        vm.stopPrank();
        assertEq(packs.getDraw(1).fulfilledAt, 0);
    }

    function testExcessFeeIsRefundedAndNothingIsKept() public {
        vm.prank(sealer);
        packs.requestDraw{value: 0.5 ether}(COMMITMENT, 10);
        assertEq(sealer.balance, 1 ether - price);
        assertEq(address(packs).balance, 0);
        assertEq(address(wrapper).balance, price);
        assertEq(packs.quote(1 gwei), price);
    }

    function testRefusesBadInput() public {
        vm.startPrank(sealer);
        vm.expectRevert(abi.encodeWithSelector(PackDraw.InsufficientFee.selector, price, price - 1));
        packs.requestDraw{value: price - 1}(COMMITMENT, 10);
        vm.expectRevert(PackDraw.EmptyCommitment.selector);
        packs.requestDraw{value: price}(bytes32(0), 10);
        vm.expectRevert(abi.encodeWithSelector(PackDraw.InvalidPackCount.selector, 1));
        packs.requestDraw{value: price}(COMMITMENT, 1);
        vm.expectRevert(abi.encodeWithSelector(PackDraw.InvalidPackCount.selector, 101));
        packs.requestDraw{value: price}(COMMITMENT, 101);
        vm.stopPrank();
        vm.expectRevert(abi.encodeWithSelector(PackDraw.UnknownDraw.selector, 0));
        packs.getDraw(0);
        vm.expectRevert(abi.encodeWithSelector(PackDraw.UnknownDraw.selector, 1));
        packs.getDraw(1);
        vm.expectRevert(PackDraw.ZeroAddress.selector);
        new PackDraw(address(0), sealer, address(wrapper), 5);
    }

    function testRequestAsksForNativePayment() public {
        _request(COMMITMENT, 10);
        assertEq(wrapper.lastExtraArgs(), abi.encodeWithSelector(bytes4(keccak256("VRF ExtraArgsV1")), true));
    }

    function testFuzzOrderHoldsEveryStoneExactlyOnce(uint256 seed, bytes32 secret, uint16 count) public view {
        count = uint16(bound(count, packs.MIN_PACKS(), packs.MAX_PACKS()));
        uint256[] memory order = packs.packOrder(seed, secret, count);
        bool[] memory seen = new bool[](count);
        for (uint256 i = 0; i < count; ++i) {
            assertLt(order[i], count);
            assertFalse(seen[order[i]]);
            seen[order[i]] = true;
        }
    }

    /// @dev Every stone should land in the first pack about equally often.
    function testOrderIsUnbiased() public view {
        uint256[6] memory hits;
        for (uint256 seed = 0; seed < 6000; ++seed) {
            hits[packs.packOrder(uint256(keccak256(abi.encode(seed))), bytes32(uint256(1)), 6)[0]]++;
        }
        for (uint256 i = 0; i < 6; ++i) {
            // Expected 1000, standard deviation about 29.
            assertApproxEqAbs(hits[i], 1000, 150);
        }
    }

    function testCommitmentCoversEveryInput() public view {
        uint256[] memory ids = new uint256[](2);
        (ids[0], ids[1]) = (10, 11);
        bytes32[] memory hashes = new bytes32[](2);
        (hashes[0], hashes[1]) = (keccak256("a"), keccak256("b"));
        bytes32 secretHash = keccak256(abi.encode(bytes32(uint256(7))));
        bytes32 base = packs.commitmentOf(address(1), ids, hashes, secretHash);

        assertTrue(base != packs.commitmentOf(address(2), ids, hashes, secretHash));
        assertTrue(base != packs.commitmentOf(address(1), ids, hashes, bytes32(0)));
        (hashes[0], hashes[1]) = (hashes[1], hashes[0]);
        assertTrue(base != packs.commitmentOf(address(1), ids, hashes, secretHash));
        (hashes[0], hashes[1]) = (hashes[1], hashes[0]);
        (ids[0], ids[1]) = (11, 10);
        assertTrue(base != packs.commitmentOf(address(1), ids, hashes, secretHash));
    }

    /// @dev The same vector is asserted by the app (`supabase/functions/_shared/packs.test.ts`), so
    ///      the server, the browser and this contract cannot drift apart.
    function testSharedVector() public {
        uint8[10] memory expected = [9, 4, 6, 1, 2, 5, 0, 8, 7, 3];
        uint256[] memory order = packs.packOrder(123456789, bytes32(uint256(0xabcdef)), 10);
        for (uint256 i = 0; i < 10; ++i) {
            assertEq(order[i], expected[i]);
        }

        vm.chainId(42161);
        deployCodeTo("PackDraw.sol:PackDraw", abi.encode(admin, sealer, address(wrapper), 5), address(0xBEEF));
        uint256[] memory ids = new uint256[](3);
        (ids[0], ids[1], ids[2]) = (12, 13, 14);
        bytes32[] memory hashes = new bytes32[](3);
        (hashes[0], hashes[1], hashes[2]) = (keccak256("a"), keccak256("b"), keccak256("c"));
        bytes32 secretHash = keccak256(abi.encode(bytes32(uint256(0xabcdef))));
        assertEq(secretHash, 0x538d0220478d294d5978dc9631f908ab0449df44cc0d048559e7b34efdb0005f);
        assertEq(
            PackDraw(address(0xBEEF)).commitmentOf(address(0xCAFE), ids, hashes, secretHash),
            0x03d9ba096e582169c3e58d968c1da7a40825194399920a7a0a6230858dee4dc2
        );
    }
}
