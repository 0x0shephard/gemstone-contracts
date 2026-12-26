// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IVRFConsumer {
    function rawFulfillRandomWords(uint256 requestId, uint256[] memory randomWords) external;
}

/// @dev Direct-funding VRF wrapper: fixed price, answers on demand. Also deployed by local e2e.
contract MockVRFV2PlusWrapper {
    uint256 public constant PRICE = 0.00001 ether;
    address public immutable link = address(0x1144);
    uint256 public lastRequestId;
    uint16 public lastConfirmations;
    bytes public lastExtraArgs;
    mapping(uint256 requestId => address consumer) public consumerOf;

    error WrongValue(uint256 value);

    function calculateRequestPriceNative(uint32, uint32) external pure returns (uint256) {
        return PRICE;
    }

    function estimateRequestPriceNative(uint32, uint32, uint256) external pure returns (uint256) {
        return PRICE;
    }

    function requestRandomWordsInNative(uint32, uint16 confirmations, uint32, bytes calldata extraArgs)
        external
        payable
        returns (uint256 requestId)
    {
        if (msg.value != PRICE) revert WrongValue(msg.value);
        requestId = ++lastRequestId;
        lastConfirmations = confirmations;
        lastExtraArgs = extraArgs;
        consumerOf[requestId] = msg.sender;
    }

    function fulfill(uint256 requestId, uint256 seed) external {
        uint256[] memory words = new uint256[](1);
        words[0] = seed;
        IVRFConsumer(consumerOf[requestId]).rawFulfillRandomWords(requestId, words);
    }
}
