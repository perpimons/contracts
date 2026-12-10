// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

interface IRewardVault {
    function token() external view returns (IERC20);
    function genesis() external view returns (uint256);
    function totalReleased() external view returns (uint256);
    function released(uint256 epoch) external view returns (bool);
    function emissionFor(uint256 epoch) external view returns (uint256);
    function closed(uint256 epoch) external view returns (bool);
    function release(uint256 epoch) external returns (uint256);
}

interface IFundedRewardVault is IRewardVault {
    function totalFunded() external view returns (uint256);
    function fund(uint256 epoch, uint256 amount) external;
}
