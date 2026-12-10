// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

interface IAllocator {
    function getThreshold() external view returns (uint256);
    function getOwners() external view returns (address[] memory);
}
