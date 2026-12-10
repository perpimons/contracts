// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {RewardReserve} from "../src/RewardReserve.sol";
import {RewardVault} from "../src/RewardVault.sol";
import {IFundedRewardVault} from "../src/interfaces/IRewardVault.sol";
import {TestToken} from "./TestToken.sol";

contract ReserveToken is TestToken {
    bool public fee;
    bool public stickyAllowance;
    address public callback;
    bytes public callbackData;
    bytes public callbackError;

    constructor() TestToken(200_000_000e18) {}

    function setFee(bool enabled) external {
        fee = enabled;
    }

    function setStickyAllowance(bool enabled) external {
        stickyAllowance = enabled;
    }

    function setCallback(address target, bytes memory data) external {
        callback = target;
        callbackData = data;
    }

    function approve(address spender, uint256 amount) public override returns (bool) {
        if (stickyAllowance && amount == 0) return true;
        return super.approve(spender, amount);
    }

    function _spendAllowance(address owner, address spender, uint256 amount) internal override {
        if (!stickyAllowance) super._spendAllowance(owner, spender, amount);
    }

    function _update(address from, address to, uint256 amount) internal override {
        uint256 tax = fee && from != address(0) && to != address(0) ? amount / 100 : 0;
        if (tax != 0) super._update(from, address(0), tax);
        super._update(from, to, amount - tax);
        if (callback != address(0)) {
            address target = callback;
            callback = address(0);
            (bool success, bytes memory result) = target.call(callbackData);
            require(!success, "reentry succeeded");
            callbackError = result;
        }
    }
}

contract AdversarialVault is IFundedRewardVault {
    IERC20 public immutable token;
    uint256 public immutable genesis;
    uint256 public totalFunded;
    uint256 public totalReleased;
    mapping(uint256 => uint256) public emissionFor;
    mapping(uint256 => bool) public released;
    uint256 public mode;
    bytes public callbackError;

    constructor(IERC20 token_, uint256 genesis_) {
        token = token_;
        genesis = genesis_;
    }

    function setMode(uint256 mode_) external {
        mode = mode_;
    }

    function closed(uint256) external pure returns (bool) {
        return false;
    }

    function release(uint256) external pure returns (uint256) {
        revert("unsupported");
    }

    function fund(uint256 epoch, uint256 amount) external {
        if (mode == 0) return;
        uint256 pulled = mode == 2 ? amount - 1 : mode == 3 ? amount + 1 : amount;
        token.transferFrom(msg.sender, address(this), pulled);
        if (mode == 1) return;
        if (mode == 4) {
            (bool success, bytes memory result) =
                msg.sender.call(abi.encodeCall(RewardReserve.allocate, (epoch, amount)));
            require(!success, "reentry succeeded");
            callbackError = result;
        }
        emissionFor[epoch] += amount;
        totalFunded += amount;
    }
}

contract ReserveSixDecimalToken is TestToken {
    constructor() TestToken(1_000e6) {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }
}

contract RewardReserveTest is Test {
    uint256 internal constant GENESIS = 100 days;
    uint256 internal constant RESERVE = 100_000_000e18;
    uint256 internal constant CAP = 500_000e18;
    address internal allocator = makeAddr("allocator");
    address internal miner = makeAddr("miner");
    ReserveToken internal token;
    RewardVault internal vault;
    RewardReserve internal reserve;

    function setUp() public {
        vm.warp(GENESIS - 1 days);
        token = new ReserveToken();
        vault = new RewardVault(token, miner, GENESIS);
        reserve = new RewardReserve(token, vault, GENESIS, allocator);
        token.approve(address(reserve), RESERVE);
        reserve.deposit(RESERVE);
    }

    function allocate(uint256 epoch, uint256 amount) internal {
        vm.prank(allocator);
        reserve.allocate(epoch, amount);
    }

    function test_depositAndAllocationConserveBalances() public {
        assertEq(reserve.totalDeposited(), RESERVE);
        assertEq(reserve.available(), RESERVE);
        allocate(0, 100_000e18);
        allocate(0, 200_000e18);
        assertEq(reserve.allocated(0), 300_000e18);
        assertEq(reserve.totalAllocated(), 300_000e18);
        assertEq(reserve.available(), RESERVE - 300_000e18);
        assertEq(vault.emissionFor(0), 300_000e18);
        assertEq(vault.totalFunded(), 300_000e18);
        assertEq(token.balanceOf(address(vault)), 300_000e18);
        assertEq(token.allowance(address(reserve), address(vault)), 0);
    }

    function test_onlyAllocatorCanCommitFunds() public {
        vm.expectRevert(RewardReserve.NotAllocator.selector);
        reserve.allocate(0, 1);
        assertEq(reserve.totalAllocated(), 0);
        assertEq(reserve.available(), RESERVE);
    }

    function test_cumulativeCapCannotBeBypassedBySplitting() public {
        allocate(0, CAP - 1);
        allocate(0, 1);
        vm.expectRevert(RewardReserve.EpochCapExceeded.selector);
        allocate(0, 1);
        assertEq(reserve.allocated(0), CAP);
        assertEq(vault.emissionFor(0), CAP);
    }

    function test_allocateOnlyTargetsNextEpochAcrossGenesisAndMidnight() public {
        assertEq(reserve.nextEpoch(), 0);
        vm.expectRevert(RewardReserve.WrongEpoch.selector);
        allocate(1, 1);
        vm.warp(GENESIS - 1);
        allocate(0, CAP);
        vm.warp(GENESIS);
        assertEq(reserve.nextEpoch(), 1);
        vm.expectRevert(RewardReserve.WrongEpoch.selector);
        allocate(0, 1);
        vm.expectRevert(RewardReserve.WrongEpoch.selector);
        allocate(2, 1);
        allocate(1, CAP);
        vm.warp(GENESIS + 1 days - 1);
        assertEq(reserve.nextEpoch(), 1);
        vm.warp(GENESIS + 1 days);
        assertEq(reserve.nextEpoch(), 2);
        vm.expectRevert(RewardReserve.WrongEpoch.selector);
        allocate(1, 1);
        allocate(2, CAP);
        assertEq(reserve.totalAllocated(), 3 * CAP);
    }

    function test_missedCapsDoNotAccumulate() public {
        vm.warp(GENESIS + 20 days);
        assertEq(reserve.nextEpoch(), 21);
        vm.expectRevert(RewardReserve.EpochCapExceeded.selector);
        allocate(21, CAP + 1);
        vm.expectRevert(RewardReserve.WrongEpoch.selector);
        allocate(20, CAP);
        allocate(21, CAP);
        assertEq(reserve.totalAllocated(), CAP);
        assertEq(reserve.allocated(0), 0);
    }

    function test_thirtyEpochsAtTheCapAllocateFifteenMillion() public {
        allocate(0, CAP);
        for (uint256 epoch = 1; epoch < 30; ++epoch) {
            vm.warp(GENESIS + (epoch - 1) * 1 days);
            allocate(epoch, CAP);
        }
        assertEq(reserve.totalAllocated(), 15_000_000e18);
    }

    function test_fullReserveRequiresTwoHundredFundedEpochs() public {
        allocate(0, CAP);
        for (uint256 epoch = 1; epoch < 200; ++epoch) {
            vm.warp(GENESIS + (epoch - 1) * 1 days);
            allocate(epoch, CAP);
        }
        assertEq(reserve.available(), 0);
        assertEq(reserve.totalAllocated(), RESERVE);
        assertEq(vault.totalFunded(), RESERVE);
        vm.warp(GENESIS + 199 days);
        vm.expectRevert(RewardReserve.InsufficientBalance.selector);
        allocate(200, 1);
        assertEq(reserve.allocated(200), 0);
        assertEq(token.allowance(address(reserve), address(vault)), 0);
    }

    function test_donationsAndExternalFundingRemainDistinct() public {
        token.transfer(address(reserve), 7);
        token.transfer(address(vault), 11);
        token.approve(address(vault), CAP);
        vault.fund(0, CAP);
        allocate(0, CAP);
        assertEq(reserve.totalDeposited(), RESERVE);
        assertEq(reserve.available() + reserve.totalAllocated(), RESERVE + 7);
        assertEq(vault.emissionFor(0), 2 * CAP);
        assertEq(vault.totalFunded(), 2 * CAP);
        assertEq(token.balanceOf(address(vault)), 2 * CAP + 11);
        vm.warp(GENESIS + 1 days);
        vm.prank(miner);
        vault.release(0);
        assertEq(token.balanceOf(address(vault)), 11);
    }

    function test_zeroAmountsAreRejected() public {
        vm.expectRevert(RewardReserve.ZeroAmount.selector);
        reserve.deposit(0);
        vm.expectRevert(RewardReserve.ZeroAmount.selector);
        allocate(0, 0);
    }

    function test_rejectsInvalidConfiguration() public {
        vm.expectRevert(RewardReserve.BadConfig.selector);
        new RewardReserve(IERC20(address(0)), vault, GENESIS, allocator);
        vm.expectRevert(RewardReserve.BadConfig.selector);
        new RewardReserve(token, IFundedRewardVault(address(0)), GENESIS, allocator);
        vm.expectRevert(RewardReserve.BadConfig.selector);
        new RewardReserve(token, vault, GENESIS, address(0));
        vm.expectRevert(RewardReserve.BadConfig.selector);
        new RewardReserve(token, vault, GENESIS + 1, allocator);
        vm.expectRevert(RewardReserve.BadConfig.selector);
        new RewardReserve(token, vault, GENESIS + 1 days, allocator);
        TestToken other = new TestToken(1e18);
        vm.expectRevert(RewardReserve.BadConfig.selector);
        new RewardReserve(other, vault, GENESIS, allocator);
        ReserveSixDecimalToken six = new ReserveSixDecimalToken();
        RewardVault sixVault = new RewardVault(six, miner, GENESIS);
        vm.expectRevert(RewardReserve.BadConfig.selector);
        new RewardReserve(six, sixVault, GENESIS, allocator);
    }

    function test_taxedDepositAndAllocationRevertAtomically() public {
        token.setFee(true);
        token.approve(address(reserve), CAP);
        vm.expectRevert(RewardReserve.InexactTransfer.selector);
        reserve.deposit(CAP);
        vm.expectRevert(RewardVault.InexactTransfer.selector);
        allocate(0, CAP);
        assertEq(reserve.totalDeposited(), RESERVE);
        assertEq(reserve.totalAllocated(), 0);
        assertEq(reserve.allocated(0), 0);
        assertEq(reserve.available(), RESERVE);
        assertEq(vault.totalFunded(), 0);
        assertEq(token.allowance(address(reserve), address(vault)), 0);
    }

    function test_residualAllowanceRejectsNonstandardToken() public {
        token.setStickyAllowance(true);
        vm.expectRevert(RewardReserve.ResidualAllowance.selector);
        allocate(0, CAP);
        assertEq(reserve.available(), RESERVE);
        assertEq(reserve.totalAllocated(), 0);
        assertEq(vault.totalFunded(), 0);
        assertEq(token.allowance(address(reserve), address(vault)), 0);
    }

    function test_tokenCannotReenterDeposit() public {
        token.approve(address(reserve), 1e18);
        token.setCallback(address(reserve), abi.encodeCall(RewardReserve.deposit, (1)));
        reserve.deposit(1e18);
        assertEq(token.callbackError(), abi.encodeWithSelector(ReentrancyGuard.ReentrancyGuardReentrantCall.selector));
        assertEq(reserve.totalDeposited(), RESERVE + 1e18);
    }

    function test_vaultMustPullAndCreditExactlyTheBudget() public {
        AdversarialVault bad = new AdversarialVault(token, GENESIS);
        RewardReserve r = new RewardReserve(token, bad, GENESIS, allocator);
        token.approve(address(r), CAP);
        r.deposit(CAP);
        for (uint256 mode; mode < 4; ++mode) {
            bad.setMode(mode);
            vm.prank(allocator);
            vm.expectRevert();
            r.allocate(0, CAP);
            assertEq(r.available(), CAP);
            assertEq(r.totalAllocated(), 0);
            assertEq(r.allocated(0), 0);
            assertEq(token.balanceOf(address(bad)), 0);
            assertEq(token.allowance(address(r), address(bad)), 0);
        }
    }

    function test_vaultCannotReenterAllocation() public {
        AdversarialVault bad = new AdversarialVault(token, GENESIS);
        RewardReserve r = new RewardReserve(token, bad, GENESIS, address(bad));
        token.approve(address(r), CAP);
        r.deposit(CAP);
        bad.setMode(4);
        vm.prank(address(bad));
        r.allocate(0, CAP);
        assertEq(bad.callbackError(), abi.encodeWithSelector(ReentrancyGuard.ReentrancyGuardReentrantCall.selector));
        assertEq(r.totalAllocated(), CAP);
        assertEq(r.allocated(0), CAP);
        assertEq(token.allowance(address(r), address(bad)), 0);
    }

    function testFuzz_splitAllocationsRespectCap(uint96 first, uint96 second) public {
        uint256 a = bound(first, 1, CAP - 1);
        uint256 b = bound(second, 1, CAP - a);
        allocate(0, a);
        allocate(0, b);
        vm.expectRevert(RewardReserve.EpochCapExceeded.selector);
        allocate(0, CAP - a - b + 1);
        assertEq(reserve.available() + reserve.totalAllocated(), RESERVE);
        assertEq(vault.totalFunded(), a + b);
    }
}
