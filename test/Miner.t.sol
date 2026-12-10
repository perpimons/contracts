// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Base} from "./Base.t.sol";
import {SurvivalMiner} from "../src/SurvivalMiner.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";

contract MinerTest is Base {
    uint256[] internal keys;
    address[] internal owners;
    uint256[] internal points;
    bytes32 internal root;
    bytes32[][] internal proofs;

    function setUp() public override {
        super.setUp();
        keys = [uint256(0xA11CE), 0xB0B, 0xCA7];
        points = [uint256(100e6), 300e6, 600e6];
        bytes32[] memory leaves = new bytes32[](3);
        for (uint256 i; i < 3; ++i) {
            hatch(keys[i]);
            owners.push(vm.addr(keys[i]));
            leaves[i] = pointsLeaf(0, i + 1, owners[i], points[i]);
        }
        (root, proofs) = tree(leaves);
        toEpochEnd(0);
        applySnapshot(0, root, bytes32(0), 1_000e6);
    }

    function test_claimBeforeFinalIsRefused() public {
        vm.expectRevert(SurvivalMiner.NotFinal.selector);
        miner.claim(0, 1, owners[0], points[0], proofs[0]);
    }

    function test_claimsSplitTheEpochProRata() public {
        vm.warp(block.timestamp + 1 days);
        uint256 e = d.vault.emissionFor(0);
        for (uint256 i; i < 3; ++i) {
            miner.claim(0, i + 1, owners[i], points[i], proofs[i]);
        }
        assertEq(d.token.balanceOf(owners[0]), e / 10);
        assertEq(d.token.balanceOf(owners[1]), e * 3 / 10);
        assertEq(d.token.balanceOf(owners[2]), e * 6 / 10);
        assertEq(miner.claimedIn(0), e);
        assertEq(d.vault.totalReleased(), e);
    }

    function test_noDoubleClaim() public {
        vm.warp(block.timestamp + 1 days);
        miner.claim(0, 1, owners[0], points[0], proofs[0]);
        vm.expectRevert(SurvivalMiner.AlreadyClaimed.selector);
        miner.claim(0, 1, owners[0], points[0], proofs[0]);
    }

    function test_inflatedPointsFailTheProof() public {
        vm.warp(block.timestamp + 1 days);
        vm.expectRevert(SurvivalMiner.BadProof.selector);
        miner.claim(0, 1, owners[0], points[0] * 2, proofs[0]);
    }

    function test_leafOwnerMustBeThePetsOwner() public {
        bytes32[] memory leaves = new bytes32[](1);
        leaves[0] = pointsLeaf(1, 1, address(0xBAD), 1e6);
        (bytes32 r, bytes32[][] memory p) = tree(leaves);
        toEpochEnd(1);
        applySnapshot(1, r, bytes32(0), 1e6);
        vm.warp(block.timestamp + 1 days);
        vm.expectRevert(SurvivalMiner.WrongOwner.selector);
        miner.claim(1, 1, address(0xBAD), 1e6, p[0]);
    }

    function test_deadBeforeCloseEarnsNothing() public {
        kill(1, uint64(registry.epochEnd(0) - 1));
        vm.warp(block.timestamp + 1 days);
        vm.expectRevert(SurvivalMiner.DeadBeforeClose.selector);
        miner.claim(0, 1, owners[0], points[0], proofs[0]);
    }

    function test_deathAfterCloseKeepsEarnedClaims() public {
        vm.warp(block.timestamp + 2 hours);
        kill(1, uint64(block.timestamp - 1 hours));
        vm.warp(block.timestamp + 1 days);
        assertGt(miner.claim(0, 1, owners[0], points[0], proofs[0]), 0);
    }

    function test_lowTotalCannotOverpay() public {
        bytes32[] memory leaves = new bytes32[](2);
        leaves[0] = pointsLeaf(1, 1, owners[0], 10);
        leaves[1] = pointsLeaf(1, 2, owners[1], 10);
        (bytes32 r, bytes32[][] memory p) = tree(leaves);
        toEpochEnd(1);
        applySnapshot(1, r, bytes32(0), 10);
        vm.warp(block.timestamp + 1 days);
        miner.claim(1, 1, owners[0], 10, p[0]);
        vm.expectRevert(SurvivalMiner.OverEmission.selector);
        miner.claim(1, 2, owners[1], 10, p[1]);
        assertEq(miner.claimedIn(1), miner.emission(1));
    }

    function test_pauseBlocksClaimsButNotTransfers() public {
        vm.warp(block.timestamp + 1 days);
        miner.claim(0, 1, owners[0], points[0], proofs[0]);
        vm.prank(guardian);
        miner.pause();
        vm.expectRevert(PausableUpgradeable.EnforcedPause.selector);
        miner.claim(0, 2, owners[1], points[1], proofs[1]);
        vm.startPrank(owners[0]);
        d.token.transfer(owners[2], 1e18);
        vm.stopPrank();
    }

    function test_claimMany() public {
        vm.warp(block.timestamp + 1 days);
        SurvivalMiner.Claim[] memory cs = new SurvivalMiner.Claim[](3);
        for (uint256 i; i < 3; ++i) {
            cs[i] = SurvivalMiner.Claim(0, i + 1, owners[i], points[i], proofs[i]);
        }
        assertEq(miner.claimMany(cs), d.vault.emissionFor(0));
    }

    function test_claimManySkipsEpochsWhoseWindowClosed() public {
        bytes32 leaf = pointsLeaf(1, 1, owners[0], 10);
        toEpochEnd(1);
        applySnapshot(1, leaf, bytes32(0), 10);
        vm.warp(miner.claimDeadline(0));
        assertTrue(miner.claimsClosed(0));
        assertFalse(miner.claimsClosed(1));
        SurvivalMiner.Claim[] memory cs = new SurvivalMiner.Claim[](2);
        cs[0] = SurvivalMiner.Claim(0, 1, owners[0], points[0], proofs[0]);
        cs[1] = SurvivalMiner.Claim(1, 1, owners[0], 10, new bytes32[](0));
        assertEq(miner.claimMany(cs), d.vault.emissionFor(1));
        assertFalse(miner.claimed(0, 1));
        assertTrue(miner.claimed(1, 1));
    }

    function test_unfundedEpochHasNoTokenLiability() public {
        bytes32 leaf = pointsLeaf(2, 1, owners[0], 10);
        toEpochEnd(2);
        applySnapshot(2, leaf, bytes32(0), 10);
        vm.warp(block.timestamp + 1 days);
        uint256 beforeBalance = d.token.balanceOf(owners[0]);
        assertEq(miner.claim(2, 1, owners[0], 10, new bytes32[](0)), 0);
        assertTrue(miner.claimed(2, 1));
        assertTrue(d.vault.released(2));
        assertEq(d.token.balanceOf(owners[0]), beforeBalance);
        assertEq(d.vault.totalReleased(), 0);
    }

    function test_claimManySkipsWhatWasAlreadyClaimed() public {
        vm.warp(block.timestamp + 1 days);
        miner.claim(0, 2, owners[1], points[1], proofs[1]);
        SurvivalMiner.Claim[] memory cs = new SurvivalMiner.Claim[](3);
        for (uint256 i; i < 3; ++i) {
            cs[i] = SurvivalMiner.Claim(0, i + 1, owners[i], points[i], proofs[i]);
        }
        uint256 e = d.vault.emissionFor(0);
        assertEq(miner.claimMany(cs), e / 10 + e * 6 / 10);
    }

    function test_disputedEpochFreezesOnlyItself() public {
        bytes32[] memory leaves = new bytes32[](1);
        leaves[0] = pointsLeaf(1, 1, owners[0], 5);
        (bytes32 r, bytes32[][] memory p) = tree(leaves);
        toEpochEnd(1);
        applySnapshot(1, r, bytes32(0), 5);
        vm.prank(guardian);
        registry.dispute(1);
        vm.warp(block.timestamp + 1 days);
        vm.expectRevert(SurvivalMiner.NotFinal.selector);
        miner.claim(1, 1, owners[0], 5, p[0]);
        miner.claim(0, 1, owners[0], points[0], proofs[0]);
    }

    function testFuzz_claimsNeverExceedEmission(uint96[5] memory raw, uint96 totalSkew) public {
        uint256[] memory pts = new uint256[](5);
        bytes32[] memory leaves = new bytes32[](5);
        uint256 sum;
        for (uint256 i; i < 5; ++i) {
            pts[i] = uint256(raw[i]) + 1;
            sum += pts[i];
        }
        uint256 total = sum > totalSkew ? sum - totalSkew : 1;
        address[] memory own = new address[](5);
        uint256[] memory ids = new uint256[](5);
        for (uint256 i; i < 5; ++i) {
            ids[i] = i < 3 ? i + 1 : hatch(0xD00 + i);
            own[i] = vm.addr(i < 3 ? keys[i] : 0xD00 + i);
            leaves[i] = pointsLeaf(1, ids[i], own[i], pts[i]);
        }
        (bytes32 r, bytes32[][] memory p) = tree(leaves);
        toEpochEnd(1);
        applySnapshot(1, r, bytes32(0), total);
        vm.warp(block.timestamp + 1 days);
        for (uint256 i; i < 5; ++i) {
            try miner.claim(1, ids[i], own[i], pts[i], p[i]) {} catch {}
            assertLe(miner.claimedIn(1), miner.emission(1));
        }
        assertLe(miner.totalClaimed(), d.vault.totalReleased());
    }
}
