// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {TestToken} from "./TestToken.sol";
import {RewardVault} from "../src/RewardVault.sol";

contract FeeToken is TestToken {
    bool public feeEnabled;

    constructor() TestToken(1_000e18) {}

    function setFee(bool enabled) external {
        feeEnabled = enabled;
    }

    function _update(address from, address to, uint256 amount) internal override {
        uint256 fee = feeEnabled && from != address(0) && to != address(0) ? amount / 100 : 0;
        if (fee != 0) super._update(from, address(0), fee);
        super._update(from, to, amount - fee);
    }
}

contract RewardVaultTest is Test {
    uint256 internal constant GENESIS = 100 days;
    address internal miner = makeAddr("miner");
    TestToken internal token;
    RewardVault internal vault;

    function setUp() public {
        vm.warp(GENESIS - 1 days);
        token = new TestToken(1_000e18);
        vault = new RewardVault(token, miner, GENESIS);
        token.approve(address(vault), type(uint256).max);
    }

    function test_fundingIsAdditiveAndSeparatePerEpoch() public {
        vault.fund(0, 100e18);
        vault.fund(0, 25e18);
        address sponsor = makeAddr("sponsor");
        token.transfer(sponsor, 50e18);
        vm.startPrank(sponsor);
        token.approve(address(vault), 50e18);
        vault.fund(1, 50e18);
        vm.stopPrank();
        assertEq(vault.emissionFor(0), 125e18);
        assertEq(vault.emissionFor(1), 50e18);
        assertEq(vault.totalFunded(), 175e18);
        assertEq(token.balanceOf(address(vault)), 175e18);
    }

    function test_epochBudgetFreezesAtStart() public {
        vault.fund(0, 100e18);
        vm.warp(GENESIS);
        vm.expectRevert(RewardVault.EpochStarted.selector);
        vault.fund(0, 1e18);
        vault.fund(1, 50e18);
        vm.warp(GENESIS + 1 days);
        vm.expectRevert(RewardVault.EpochStarted.selector);
        vault.fund(0, 1e18);
        vm.expectRevert(RewardVault.EpochStarted.selector);
        vault.fund(1, 1e18);
        assertEq(vault.emissionFor(0), 100e18);
        assertEq(vault.emissionFor(1), 50e18);
    }

    function test_releaseRequiresBeneficiaryAndClosedEpoch() public {
        vault.fund(0, 100e18);
        vm.expectRevert(RewardVault.NotBeneficiary.selector);
        vault.release(0);
        vm.prank(miner);
        vm.expectRevert(RewardVault.EpochOpen.selector);
        vault.release(0);
        vm.warp(GENESIS + 1 days - 1);
        vm.prank(miner);
        vm.expectRevert(RewardVault.EpochOpen.selector);
        vault.release(0);
        vm.warp(GENESIS + 1 days);
        vm.prank(miner);
        assertEq(vault.release(0), 100e18);
        vm.prank(miner);
        vm.expectRevert(RewardVault.AlreadyReleased.selector);
        vault.release(0);
        assertEq(vault.totalReleased(), 100e18);
        assertEq(token.balanceOf(miner), 100e18);
    }

    function test_unfundedEpochReleasesZeroOnce() public {
        vm.warp(GENESIS + 1 days);
        vm.prank(miner);
        assertEq(vault.release(0), 0);
        assertTrue(vault.released(0));
        assertEq(vault.totalReleased(), 0);
        vm.prank(miner);
        vm.expectRevert(RewardVault.AlreadyReleased.selector);
        vault.release(0);
        vm.expectRevert(RewardVault.EpochStarted.selector);
        vault.fund(0, 1e18);
    }

    function test_directTransfersNeverIncreaseBudgets() public {
        vault.fund(0, 100e18);
        token.transfer(address(vault), 40e18);
        vm.warp(GENESIS + 2 days);
        vm.startPrank(miner);
        assertEq(vault.release(0), 100e18);
        assertEq(vault.release(1), 0);
        vm.stopPrank();
        assertEq(token.balanceOf(address(vault)), 40e18);
        assertEq(vault.totalFunded(), 100e18);
    }

    function test_transferFeeFundingRevertsWithoutCommitment() public {
        FeeToken taxed = new FeeToken();
        RewardVault v = new RewardVault(taxed, miner, GENESIS);
        taxed.approve(address(v), 100e18);
        taxed.setFee(true);
        vm.expectRevert(RewardVault.InexactTransfer.selector);
        v.fund(0, 100e18);
        assertEq(v.emissionFor(0), 0);
        assertEq(v.totalFunded(), 0);
        assertEq(taxed.balanceOf(address(v)), 0);
        assertEq(taxed.balanceOf(address(this)), 1_000e18);
    }

    function test_transferFeeReleaseRevertsWithoutConsumingBudget() public {
        FeeToken taxed = new FeeToken();
        RewardVault v = new RewardVault(taxed, miner, GENESIS);
        taxed.approve(address(v), 100e18);
        v.fund(0, 100e18);
        taxed.setFee(true);
        vm.warp(GENESIS + 1 days);
        vm.prank(miner);
        vm.expectRevert(RewardVault.InexactTransfer.selector);
        v.release(0);
        assertFalse(v.released(0));
        assertEq(v.totalReleased(), 0);
        assertEq(taxed.balanceOf(address(v)), 100e18);
        assertEq(taxed.balanceOf(miner), 0);
    }

    function test_rejectsInvalidConfigurationAndZeroFunding() public {
        vm.expectRevert(RewardVault.BadGenesis.selector);
        new RewardVault(token, miner, GENESIS + 1);
        vm.expectRevert(RewardVault.BadConfig.selector);
        new RewardVault(IERC20(address(0)), miner, GENESIS);
        vm.expectRevert(RewardVault.BadConfig.selector);
        new RewardVault(IERC20(address(1)), miner, GENESIS);
        vm.expectRevert(RewardVault.BadConfig.selector);
        new RewardVault(token, address(0), GENESIS);
        vm.expectRevert(RewardVault.ZeroAmount.selector);
        vault.fund(0, 0);
    }

    function testFuzz_releaseOnlyCommittedAmounts(uint96 first, uint96 second, bool reverse) public {
        uint256 a = bound(first, 1, 400e18);
        uint256 b = bound(second, 1, 400e18);
        vault.fund(0, a);
        vault.fund(1, b);
        vm.warp(GENESIS + 2 days);
        vm.startPrank(miner);
        assertEq(vault.release(reverse ? 1 : 0), reverse ? b : a);
        assertEq(vault.release(reverse ? 0 : 1), reverse ? a : b);
        vm.stopPrank();
        assertEq(vault.totalReleased(), a + b);
        assertEq(vault.totalFunded(), a + b);
        assertEq(token.balanceOf(miner), a + b);
        assertEq(token.balanceOf(address(vault)), 0);
    }
}
