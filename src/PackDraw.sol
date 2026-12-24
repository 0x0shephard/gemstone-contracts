// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {
    VRFV2PlusWrapperConsumerBase
} from "chainlink-brownie-contracts/contracts/src/v0.8/vrf/dev/VRFV2PlusWrapperConsumerBase.sol";
import {VRFV2PlusClient} from "chainlink-brownie-contracts/contracts/src/v0.8/vrf/dev/libraries/VRFV2PlusClient.sol";

/// @title PackDraw
/// @notice Provably fair shuffles for Digital Carat discovery packs, using Chainlink VRF v2.5.
///
/// A pool of N stones is sealed into N packs, one stone each. Sealing works in three steps:
///
/// 1. The sealer publishes a commitment to the whole pool: the stones, the packs (by the hash of
///    each claim code) and the hash of a secret. See {commitmentOf}.
/// 2. Chainlink VRF returns one random seed, which nobody can predict or choose.
/// 3. {packOrder} combines seed and secret into the order that puts one stone in each pack.
///
/// Everything the operator controls is fixed before the seed exists, so the operator cannot steer
/// the result. The secret only keeps the result private: without it the public seed would show what
/// is in every unopened pack. Once a pool is finished the secret and the code hashes are published,
/// and anyone can recompute the commitment and the order here.
///
/// A commitment can be drawn once, and draws are numbered, so a repeated or abandoned draw is
/// visible to everyone. The contract holds no stones and keeps no money.
contract PackDraw is AccessControl, VRFV2PlusWrapperConsumerBase {
    bytes32 public constant SEALER_ROLE = keccak256("SEALER_ROLE");

    uint16 public constant MIN_PACKS = 2;
    uint16 public constant MAX_PACKS = 100;

    uint32 internal constant CALLBACK_GAS_LIMIT = 150_000;
    uint32 internal constant NUM_WORDS = 1;

    struct Draw {
        bytes32 commitment;
        uint256 requestId;
        uint256 seed;
        address sealer;
        uint64 requestedAt;
        /// @dev Zero until Chainlink answers. The seed itself may legitimately be any number.
        uint64 fulfilledAt;
        uint16 packCount;
    }

    /// @notice L2 blocks Chainlink waits before answering a request.
    uint16 public immutable REQUEST_CONFIRMATIONS;

    uint256 public drawCount;

    mapping(uint256 drawId => Draw draw) private _draws;
    mapping(bytes32 commitment => uint256 drawId) public drawIdOf;
    mapping(uint256 requestId => uint256 drawId) public drawIdOfRequest;

    event DrawRequested(
        uint256 indexed drawId, bytes32 indexed commitment, uint256 requestId, uint16 packCount, address sealer
    );
    event DrawFulfilled(uint256 indexed drawId, bytes32 indexed commitment, uint256 seed);

    error ZeroAddress();
    error EmptyCommitment();
    error InvalidPackCount(uint256 packCount);
    error AlreadyDrawn(uint256 drawId);
    error UnknownDraw(uint256 drawId);
    error InsufficientFee(uint256 required, uint256 provided);
    error RefundFailed();

    constructor(address admin, address sealer, address vrfWrapper, uint16 requestConfirmations)
        VRFV2PlusWrapperConsumerBase(vrfWrapper)
    {
        if (admin == address(0) || sealer == address(0)) revert ZeroAddress();
        REQUEST_CONFIRMATIONS = requestConfirmations;
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _grantRole(SEALER_ROLE, sealer);
    }

    /// @notice Asks Chainlink for the seed that will shuffle the committed pool.
    /// @dev Send at least {quote}; the rest is returned in the same transaction.
    function requestDraw(bytes32 commitment, uint16 packCount)
        external
        payable
        onlyRole(SEALER_ROLE)
        returns (uint256 drawId)
    {
        if (commitment == bytes32(0)) revert EmptyCommitment();
        if (packCount < MIN_PACKS || packCount > MAX_PACKS) revert InvalidPackCount(packCount);
        if (drawIdOf[commitment] != 0) revert AlreadyDrawn(drawIdOf[commitment]);

        uint256 fee = i_vrfV2PlusWrapper.calculateRequestPriceNative(CALLBACK_GAS_LIMIT, NUM_WORDS);
        if (msg.value < fee) revert InsufficientFee(fee, msg.value);

        drawId = ++drawCount;
        drawIdOf[commitment] = drawId;

        (uint256 requestId,) = requestRandomnessPayInNative(
            CALLBACK_GAS_LIMIT,
            REQUEST_CONFIRMATIONS,
            NUM_WORDS,
            VRFV2PlusClient._argsToBytes(VRFV2PlusClient.ExtraArgsV1({nativePayment: true}))
        );
        drawIdOfRequest[requestId] = drawId;
        _draws[drawId] = Draw({
            commitment: commitment,
            requestId: requestId,
            seed: 0,
            sealer: msg.sender,
            requestedAt: uint64(block.timestamp),
            fulfilledAt: 0,
            packCount: packCount
        });
        emit DrawRequested(drawId, commitment, requestId, packCount, msg.sender);

        if (msg.value > fee) {
            (bool refunded,) = msg.sender.call{value: msg.value - fee}("");
            if (!refunded) revert RefundFailed();
        }
    }

    /// @dev Called by the VRF wrapper only (checked in the base contract). Never reverts: Chainlink
    ///      does not retry a failed callback. An unknown or repeated request changes nothing.
    function fulfillRandomWords(uint256 requestId, uint256[] memory randomWords) internal override {
        uint256 drawId = drawIdOfRequest[requestId];
        if (drawId == 0 || randomWords.length == 0) return;
        Draw storage draw = _draws[drawId];
        if (draw.fulfilledAt != 0) return;
        draw.seed = randomWords[0];
        draw.fulfilledAt = uint64(block.timestamp);
        emit DrawFulfilled(drawId, draw.commitment, randomWords[0]);
    }

    function getDraw(uint256 drawId) external view returns (Draw memory) {
        if (drawId == 0 || drawId > drawCount) revert UnknownDraw(drawId);
        return _draws[drawId];
    }

    /// @notice The Chainlink fee in wei for one draw at a given gas price.
    function quote(uint256 gasPriceWei) external view returns (uint256) {
        return i_vrfV2PlusWrapper.estimateRequestPriceNative(CALLBACK_GAS_LIMIT, NUM_WORDS, gasPriceWei);
    }

    /// @notice What the sealer commits to before the draw.
    /// @param nft The collection the stones belong to.
    /// @param tokenIds The stones, in the order {packOrder} refers to.
    /// @param packHashes The hash of each pack's claim code; pack 1 is the first entry.
    /// @param secretHash `keccak256(abi.encode(secret))`.
    function commitmentOf(address nft, uint256[] calldata tokenIds, bytes32[] calldata packHashes, bytes32 secretHash)
        external
        view
        returns (bytes32)
    {
        return keccak256(abi.encode(block.chainid, address(this), nft, tokenIds, packHashes, secretHash));
    }

    /// @notice Which stone each pack holds: pack `i` holds `tokenIds[order[i]]`.
    /// @dev Fisher–Yates. The modulo bias is below 2^-249 for the largest pool.
    function packOrder(uint256 seed, bytes32 secret, uint16 packCount) external pure returns (uint256[] memory order) {
        if (packCount < MIN_PACKS || packCount > MAX_PACKS) revert InvalidPackCount(packCount);
        bytes32 entropy = keccak256(abi.encode(seed, secret));
        order = new uint256[](packCount);
        for (uint256 i = 0; i < packCount; ++i) {
            order[i] = i;
        }
        for (uint256 i = packCount - 1; i > 0; --i) {
            uint256 j = uint256(keccak256(abi.encode(entropy, i))) % (i + 1);
            (order[i], order[j]) = (order[j], order[i]);
        }
    }
}
