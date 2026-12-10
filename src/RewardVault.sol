// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IFundedRewardVault} from "./interfaces/IRewardVault.sol";

/// Funded budgets freeze at epoch start. Only the miner can release them, after the epoch closes.
/// Direct token transfers are not assigned to a budget and cannot be recovered.
contract RewardVault is IFundedRewardVault, ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 public constant EPOCH = 1 days;

    IERC20 public immutable override token;
    address public immutable beneficiary;
    uint256 public immutable override genesis;

    uint256 public override totalFunded;
    uint256 public override totalReleased;
    mapping(uint256 epoch => uint256) public override emissionFor;
    mapping(uint256 epoch => bool) public override released;

    event Funded(uint256 indexed epoch, address indexed funder, uint256 amount, uint256 budget);
    event Released(uint256 indexed epoch, uint256 amount);

    error BadConfig();
    error BadGenesis();
    error ZeroAmount();
    error EpochStarted();
    error EpochOpen();
    error NotBeneficiary();
    error AlreadyReleased();
    error InexactTransfer();

    constructor(IERC20 token_, address beneficiary_, uint256 genesis_) {
        if (genesis_ % EPOCH != 0) revert BadGenesis();
        if (address(token_).code.length == 0 || beneficiary_ == address(0)) revert BadConfig();
        token = token_;
        beneficiary = beneficiary_;
        genesis = genesis_;
    }

    function fund(uint256 epoch, uint256 amount) external override nonReentrant {
        if (block.timestamp >= genesis + epoch * EPOCH) revert EpochStarted();
        if (amount == 0) revert ZeroAmount();

        uint256 beforeBalance = token.balanceOf(address(this));
        uint256 beforeFunder = token.balanceOf(msg.sender);
        token.safeTransferFrom(msg.sender, address(this), amount);
        if (
            token.balanceOf(address(this)) != beforeBalance + amount
                || token.balanceOf(msg.sender) + amount != beforeFunder
        ) revert InexactTransfer();

        emissionFor[epoch] += amount;
        totalFunded += amount;
        emit Funded(epoch, msg.sender, amount, emissionFor[epoch]);
    }

    function closed(uint256 epoch) public view override returns (bool) {
        return block.timestamp >= genesis + (epoch + 1) * EPOCH;
    }

    function release(uint256 epoch) external override nonReentrant returns (uint256 amount) {
        if (msg.sender != beneficiary) revert NotBeneficiary();
        if (!closed(epoch)) revert EpochOpen();
        if (released[epoch]) revert AlreadyReleased();

        released[epoch] = true;
        amount = emissionFor[epoch];
        totalReleased += amount;
        if (amount != 0) {
            uint256 beforeBalance = token.balanceOf(address(this));
            uint256 beforeRecipient = token.balanceOf(beneficiary);
            token.safeTransfer(beneficiary, amount);
            if (
                token.balanceOf(address(this)) + amount != beforeBalance
                    || token.balanceOf(beneficiary) != beforeRecipient + amount
            ) revert InexactTransfer();
        }
        emit Released(epoch, amount);
    }
}
