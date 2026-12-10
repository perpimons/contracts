// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IRewardReserve} from "./interfaces/IRewardReserve.sol";
import {IFundedRewardVault} from "./interfaces/IRewardVault.sol";

/// Holds unallocated rewards. Its only outgoing route funds the next epoch at the fixed vault. The miner returns
/// expired and unclaimable epoch balances through `deposit`.
contract RewardReserve is ReentrancyGuard, IRewardReserve {
    using SafeERC20 for IERC20;

    uint256 public constant EPOCH = 1 days;
    uint256 public constant EPOCH_CAP = 500_000e18;

    IERC20 public immutable token;
    IFundedRewardVault public immutable vault;
    uint256 public immutable genesis;
    address public immutable allocator;

    /// Sum of `deposit` calls. Direct transfers raise `available()` but not this.
    uint256 public totalDeposited;
    uint256 public totalAllocated;
    mapping(uint256 epoch => uint256) public allocated;

    event Deposited(address indexed depositor, uint256 amount);
    event Allocated(uint256 indexed epoch, uint256 amount, uint256 cumulativeEpoch);

    error BadConfig();
    error NotAllocator();
    error WrongEpoch();
    error ZeroAmount();
    error EpochCapExceeded();
    error InsufficientBalance();
    error InexactTransfer();
    error IncorrectBudget();
    error ResidualAllowance();

    constructor(IERC20 token_, IFundedRewardVault vault_, uint256 genesis_, address allocator_) {
        if (
            address(token_).code.length == 0 || address(vault_).code.length == 0 || allocator_ == address(0)
                || genesis_ % EPOCH != 0
        ) revert BadConfig();
        if (
            IERC20Metadata(address(token_)).decimals() != 18 || address(vault_.token()) != address(token_)
                || vault_.genesis() != genesis_
        ) revert BadConfig();
        token = token_;
        vault = vault_;
        genesis = genesis_;
        allocator = allocator_;
    }

    function available() public view returns (uint256) {
        return token.balanceOf(address(this));
    }

    function nextEpoch() public view returns (uint256) {
        return block.timestamp < genesis ? 0 : (block.timestamp - genesis) / EPOCH + 1;
    }

    function deposit(uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();
        uint256 beforeBalance = available();
        uint256 beforeDepositor = token.balanceOf(msg.sender);
        token.safeTransferFrom(msg.sender, address(this), amount);
        if (available() != beforeBalance + amount || token.balanceOf(msg.sender) + amount != beforeDepositor) {
            revert InexactTransfer();
        }
        totalDeposited += amount;
        emit Deposited(msg.sender, amount);
    }

    function allocate(uint256 expectedEpoch, uint256 amount) external nonReentrant {
        if (msg.sender != allocator) revert NotAllocator();
        if (expectedEpoch != nextEpoch()) revert WrongEpoch();
        if (amount == 0) revert ZeroAmount();
        uint256 cumulative = allocated[expectedEpoch] + amount;
        if (cumulative > EPOCH_CAP) revert EpochCapExceeded();

        uint256 beforeBalance = available();
        if (amount > beforeBalance) revert InsufficientBalance();
        uint256 beforeVault = token.balanceOf(address(vault));
        uint256 beforeBudget = vault.emissionFor(expectedEpoch);
        uint256 beforeFunded = vault.totalFunded();
        allocated[expectedEpoch] = cumulative;
        totalAllocated += amount;

        token.forceApprove(address(vault), amount);
        vault.fund(expectedEpoch, amount);
        token.forceApprove(address(vault), 0);
        if (token.allowance(address(this), address(vault)) != 0) revert ResidualAllowance();
        if (available() + amount != beforeBalance || token.balanceOf(address(vault)) != beforeVault + amount) {
            revert InexactTransfer();
        }
        if (vault.emissionFor(expectedEpoch) != beforeBudget + amount || vault.totalFunded() != beforeFunded + amount) {
            revert IncorrectBudget();
        }
        emit Allocated(expectedEpoch, amount, cumulative);
    }
}
