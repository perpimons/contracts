// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {RewardReserve} from "../../src/RewardReserve.sol";
import {IAllocator} from "../../src/interfaces/IAllocator.sol";

/// Local 2-of-3 stand-in for the reserve allocator. Deploy accepts any allocator that reports three distinct owners and
/// a threshold of two.
contract LocalAllocator is IAllocator {
    address[] internal owners;
    mapping(address => bool) public isOwner;
    mapping(bytes32 => mapping(address => bool)) public approved;
    mapping(bytes32 => uint256) public approvals;
    uint256 public nonce;

    constructor(address[] memory owners_) {
        require(owners_.length == 3, "three owners required");
        for (uint256 i; i < owners_.length; ++i) {
            require(owners_[i] != address(0) && !isOwner[owners_[i]], "invalid owner");
            isOwner[owners_[i]] = true;
        }
        owners = owners_;
    }

    function getThreshold() external pure returns (uint256) {
        return 2;
    }

    function getOwners() external view returns (address[] memory) {
        return owners;
    }

    function approveAllocation(RewardReserve reserve, uint256 epoch, uint256 amount, uint256 expectedNonce) external {
        require(isOwner[msg.sender], "not an owner");
        require(expectedNonce == nonce, "stale nonce");
        bytes32 operation = keccak256(abi.encode(reserve, epoch, amount, expectedNonce));
        require(!approved[operation][msg.sender], "already approved");
        approved[operation][msg.sender] = true;
        if (++approvals[operation] == 2) {
            ++nonce;
            reserve.allocate(epoch, amount);
        }
    }
}
