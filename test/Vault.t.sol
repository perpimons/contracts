// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Base} from "./Base.t.sol";
import {RewardVault} from "../src/RewardVault.sol";
import {SurvivalMiner} from "../src/SurvivalMiner.sol";

/// A hostile miner upgrade that tries to release budgets early or twice and sweep them.
contract GreedyMiner is SurvivalMiner {
    function grab(uint256 epoch) external returns (uint256) {
        return vault.release(epoch);
    }

    function sweep(address to) external {
        token.transfer(to, token.balanceOf(address(this)));
    }
}

contract VaultTest is Base {
    function test_setUpFundsTheFirstTwoEpochs() public view {
        assertEq(d.token.totalSupply(), SUPPLY);
        assertEq(d.token.balanceOf(address(d.vault)), 7_980_000e18);
        assertEq(d.token.balanceOf(treasury), SUPPLY - 7_980_000e18);
        assertEq(d.vault.emissionFor(0), 4_000_000e18);
        assertEq(d.vault.emissionFor(1), 3_980_000e18);
        assertEq(d.vault.emissionFor(2), 0);
    }

    function test_releaseOnlyByMinerAfterClose() public {
        vm.expectRevert(RewardVault.NotBeneficiary.selector);
        d.vault.release(0);
        vm.prank(address(miner));
        vm.expectRevert(RewardVault.EpochOpen.selector);
        d.vault.release(0);
        toEpochEnd(0);
        vm.prank(address(miner));
        assertEq(d.vault.release(0), 4_000_000e18);
        vm.prank(address(miner));
        vm.expectRevert(RewardVault.AlreadyReleased.selector);
        d.vault.release(0);
    }

    function testFuzz_releasesNeverExceedFunding(uint16 epochs) public {
        uint256 n = bound(epochs, 1, 2_000);
        vm.warp(GENESIS + (n + 1) * 1 days);
        uint256 sum;
        for (uint256 e; e < n; e += 1 + n / 50) {
            vm.prank(address(miner));
            sum += d.vault.release(e);
        }
        assertEq(sum, d.vault.totalReleased());
        assertLe(sum, d.vault.totalFunded());
        assertEq(d.token.balanceOf(address(d.vault)), d.vault.totalFunded() - sum);
    }

    function test_anUpgradedMinerReleasesOnlyClosedBudgetsOnce() public {
        GreedyMiner evil = new GreedyMiner();
        bytes memory call = abi.encodeCall(miner.upgradeToAndCall, (address(evil), ""));

        vm.expectRevert();
        miner.upgradeToAndCall(address(evil), "");

        vm.prank(admin);
        d.timelock.schedule(address(miner), 0, call, bytes32(0), bytes32(0), 2 days);
        vm.prank(admin);
        vm.expectRevert();
        d.timelock.execute(address(miner), 0, call, bytes32(0), bytes32(0));
        vm.warp(block.timestamp + 2 days);
        vm.prank(admin);
        d.timelock.execute(address(miner), 0, call, bytes32(0), bytes32(0));

        GreedyMiner g = GreedyMiner(address(miner));
        vm.expectRevert(RewardVault.EpochOpen.selector);
        g.grab(5);
        uint256 got = g.grab(0);
        assertEq(got, d.vault.emissionFor(0));
        vm.expectRevert(RewardVault.AlreadyReleased.selector);
        g.grab(0);
        g.sweep(address(this));
        assertEq(d.token.balanceOf(address(this)), d.vault.emissionFor(0));
        assertEq(d.token.balanceOf(address(d.vault)), d.vault.totalFunded() - got);
        assertEq(g.grab(1), 3_980_000e18);
        assertEq(d.token.balanceOf(address(d.vault)), 0);
        vm.expectRevert(RewardVault.AlreadyReleased.selector);
        g.grab(1);
        vm.expectRevert(RewardVault.EpochOpen.selector);
        g.grab(2);
    }
}
