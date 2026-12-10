// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Base} from "./Base.t.sol";
import {LocalAllocator} from "../script/fixtures/LocalAllocator.sol";
import {RewardReserve} from "../src/RewardReserve.sol";
import {SurvivalMiner} from "../src/SurvivalMiner.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";

contract DrainingMiner is SurvivalMiner {
    function drain(uint256 epoch, address recipient) external {
        if (!vault.released(epoch)) vault.release(epoch);
        token.transfer(recipient, token.balanceOf(address(this)));
    }
}

contract ReserveFlowTest is Base {
    uint256 internal constant RESERVE = 100_000_000e18;

    function setUp() public override {
        super.setUp();
        vm.startPrank(treasury);
        d.token.approve(address(d.reserve), RESERVE);
        d.reserve.deposit(RESERVE);
        vm.stopPrank();
    }

    function fund(uint256 amount) internal {
        vm.warp(GENESIS + 1 days);
        approve(2, amount);
    }

    function approve(uint256 epoch, uint256 amount) internal {
        LocalAllocator allocator = LocalAllocator(d.reserve.allocator());
        uint256 nonce = allocator.nonce();
        vm.prank(signerAddrs[0]);
        allocator.approveAllocation(d.reserve, epoch, amount, nonce);
        vm.prank(signerAddrs[1]);
        allocator.approveAllocation(d.reserve, epoch, amount, nonce);
    }

    function test_reserveAllocationFlowsThroughFinalizedClaim() public {
        uint256 id = hatch(0xA11CE);
        address owner = vm.addr(0xA11CE);
        fund(100_000e18);
        assertEq(d.reserve.available(), RESERVE - 100_000e18);
        assertEq(d.vault.emissionFor(2), 100_000e18);
        toEpochEnd(2);
        applySnapshot(2, pointsLeaf(2, id, owner, 10), bytes32(0), 10);
        vm.warp(block.timestamp + 1 days);
        assertEq(miner.claim(2, id, owner, 10, new bytes32[](0)), 100_000e18);
        assertEq(d.token.balanceOf(owner), 100_000e18);
        assertEq(d.reserve.totalAllocated(), 100_000e18);
        assertEq(d.reserve.available(), RESERVE - 100_000e18);
        assertEq(d.vault.totalReleased(), 100_000e18);
        assertEq(miner.totalClaimed(), 100_000e18);
    }

    function test_zeroPointEpochReturnsToReserveOnceFinal() public {
        fund(100_000e18);
        toEpochEnd(2);
        applySnapshot(2, bytes32(0), bytes32(0), 0);
        assertFalse(miner.recyclable(2));
        vm.expectRevert(SurvivalMiner.NotRecyclable.selector);
        miner.recycle(2);

        vm.warp(block.timestamp + 1 days);
        assertTrue(miner.recyclable(2));
        vm.expectEmit(address(miner));
        emit SurvivalMiner.Recycled(2, 100_000e18);
        vm.prank(makeAddr("anyone"));
        assertEq(miner.recycle(2), 100_000e18);

        assertEq(d.reserve.available(), RESERVE);
        assertEq(d.reserve.totalDeposited(), RESERVE + 100_000e18);
        assertEq(d.reserve.totalAllocated(), 100_000e18);
        assertTrue(d.vault.released(2));
        assertEq(d.vault.totalReleased(), 100_000e18);
        assertEq(miner.totalRecycled(), 100_000e18);
        assertEq(d.token.balanceOf(address(miner)), 0);
        assertEq(d.token.allowance(address(miner), address(d.reserve)), 0);
        assertFalse(miner.recyclable(2));
        vm.expectRevert(SurvivalMiner.NotRecyclable.selector);
        miner.recycle(2);
    }

    function threePets(uint256 budget)
        internal
        returns (uint256[] memory ids, address[] memory owners, bytes32[][] memory proofs)
    {
        bytes32[] memory leaves = new bytes32[](3);
        owners = new address[](3);
        ids = new uint256[](3);
        for (uint256 i; i < 3; ++i) {
            uint256 key = 0x100 + i;
            ids[i] = hatch(key);
            owners[i] = vm.addr(key);
            leaves[i] = pointsLeaf(2, ids[i], owners[i], 1);
        }
        bytes32 root;
        (root, proofs) = tree(leaves);
        fund(budget);
        toEpochEnd(2);
        applySnapshot(2, root, bytes32(0), 3);
        vm.warp(block.timestamp + 1 days);
    }

    function test_dustReturnsOnceEveryPointIsClaimed() public {
        (uint256[] memory ids, address[] memory owners, bytes32[][] memory proofs) = threePets(10);
        assertEq(miner.claim(2, ids[0], owners[0], 1, proofs[0]), 3);
        assertEq(miner.claim(2, ids[1], owners[1], 1, proofs[1]), 3);
        assertFalse(miner.recyclable(2));
        assertEq(miner.claim(2, ids[2], owners[2], 1, proofs[2]), 3);
        assertEq(miner.claimedPoints(2), 3);
        assertTrue(miner.recyclable(2));
        assertEq(miner.recycle(2), 1);
        assertEq(d.token.balanceOf(address(miner)), 0);
        assertEq(d.reserve.available(), RESERVE - 10 + 1);
    }

    function test_unclaimedRewardsReturnWhenTheClaimWindowCloses() public {
        (uint256[] memory ids, address[] memory owners, bytes32[][] memory proofs) = threePets(10);
        uint256 deadline = registry.snapshot(2).finalAt + miner.CLAIM_WINDOW();
        assertEq(miner.claimDeadline(2), deadline);
        assertEq(miner.claim(2, ids[0], owners[0], 1, proofs[0]), 3);

        vm.warp(deadline - 1);
        assertFalse(miner.recyclable(2));
        assertFalse(miner.claimsClosed(2));
        assertEq(miner.claim(2, ids[1], owners[1], 1, proofs[1]), 3);

        vm.warp(deadline);
        assertTrue(miner.claimsClosed(2));
        vm.expectRevert(SurvivalMiner.ClaimsClosed.selector);
        miner.claim(2, ids[2], owners[2], 1, proofs[2]);
        assertEq(miner.recycle(2), 4);
        assertEq(d.reserve.available(), RESERVE - 10 + 4);
        assertEq(miner.totalClaimed() + miner.totalRecycled(), d.vault.totalReleased());
        vm.expectRevert(SurvivalMiner.ClaimsClosed.selector);
        miner.claim(2, ids[2], owners[2], 1, proofs[2]);
    }

    function test_anEpochNobodyClaimedIsPulledFromTheVaultOnRecycle() public {
        uint256 id = hatch(0xA11CE);
        fund(100_000e18);
        toEpochEnd(2);
        applySnapshot(2, pointsLeaf(2, id, vm.addr(0xA11CE), 10), bytes32(0), 10);
        vm.warp(miner.claimDeadline(2));
        assertFalse(d.vault.released(2));
        assertEq(miner.recycle(2), 100_000e18);
        assertEq(d.token.balanceOf(address(d.vault)), d.vault.totalFunded() - d.vault.totalReleased());
        assertEq(d.reserve.available(), RESERVE);
    }

    function test_recycledTokensFundLaterEpochsUnderTheSameCap() public {
        fund(500_000e18);
        toEpochEnd(2);
        applySnapshot(2, bytes32(0), bytes32(0), 0);
        vm.warp(block.timestamp + 1 days);
        miner.recycle(2);

        uint256 next = d.reserve.nextEpoch();
        approve(next, 500_000e18);
        assertEq(d.vault.emissionFor(next), 500_000e18);
        LocalAllocator allocator = LocalAllocator(d.reserve.allocator());
        uint256 nonce = allocator.nonce();
        vm.prank(signerAddrs[0]);
        allocator.approveAllocation(d.reserve, next, 1, nonce);
        vm.prank(signerAddrs[1]);
        vm.expectRevert(RewardReserve.EpochCapExceeded.selector);
        allocator.approveAllocation(d.reserve, next, 1, nonce);
    }

    function test_aDisputedEpochWaitsAndItsRepostRestartsTheWindow() public {
        uint256 id = hatch(0xA11CE);
        address owner = vm.addr(0xA11CE);
        fund(100_000e18);
        toEpochEnd(2);
        applySnapshot(2, pointsLeaf(2, id, owner, 10), bytes32(0), 10);
        vm.prank(guardian);
        registry.dispute(2);

        vm.warp(block.timestamp + miner.CLAIM_WINDOW() + 2 days);
        assertFalse(miner.recyclable(2));
        vm.expectRevert(SurvivalMiner.NotRecyclable.selector);
        miner.recycle(2);

        applySnapshot(2, pointsLeaf(2, id, owner, 10), bytes32(0), 10);
        assertEq(miner.claimDeadline(2), block.timestamp + 1 days + miner.CLAIM_WINDOW());
        vm.warp(block.timestamp + 1 days);
        assertEq(miner.claim(2, id, owner, 10, new bytes32[](0)), 100_000e18);
        assertTrue(miner.recyclable(2));
        assertEq(miner.recycle(2), 0);
    }

    function test_recycleStopsWhileTheMinerIsPaused() public {
        fund(100_000e18);
        toEpochEnd(2);
        applySnapshot(2, bytes32(0), bytes32(0), 0);
        vm.warp(block.timestamp + 1 days);
        vm.prank(guardian);
        miner.pause();
        vm.expectRevert(PausableUpgradeable.EnforcedPause.selector);
        miner.recycle(2);
        vm.prank(guardian);
        miner.unpause();
        assertEq(miner.recycle(2), 100_000e18);
    }

    function test_aPauseNeverRunsOutAClaimWindow() public {
        (uint256[] memory ids, address[] memory owners, bytes32[][] memory proofs) = threePets(10);
        uint256 deadline = miner.claimDeadline(2);
        vm.prank(guardian);
        miner.pause();
        vm.warp(block.timestamp + 40 days);
        assertEq(miner.claimDeadline(2), deadline + 40 days);
        assertFalse(miner.recyclable(2));
        vm.prank(guardian);
        miner.unpause();
        assertEq(miner.pausedFor(), 40 days);
        assertEq(miner.claim(2, ids[0], owners[0], 1, proofs[0]), 3);
        vm.warp(deadline + 40 days);
        assertTrue(miner.recyclable(2));
        assertEq(miner.recycle(2), 7);
    }

    function test_anUnfundedEpochRecyclesNothing() public {
        vm.warp(GENESIS + 1 days);
        toEpochEnd(2);
        applySnapshot(2, bytes32(0), bytes32(0), 0);
        vm.warp(block.timestamp + 1 days);
        assertEq(miner.recycle(2), 0);
        assertTrue(miner.recycled(2));
        assertEq(d.reserve.available(), RESERVE);
        assertEq(d.reserve.totalDeposited(), RESERVE);
    }

    function test_localAllocatorNeedsTwoDifferentOwners() public {
        vm.warp(GENESIS + 1 days);
        LocalAllocator allocator = LocalAllocator(d.reserve.allocator());
        vm.expectRevert("not an owner");
        allocator.approveAllocation(d.reserve, 2, 1e18, 0);
        vm.startPrank(signerAddrs[0]);
        allocator.approveAllocation(d.reserve, 2, 1e18, 0);
        vm.expectRevert("already approved");
        allocator.approveAllocation(d.reserve, 2, 1e18, 0);
        vm.stopPrank();
        assertEq(d.reserve.totalAllocated(), 0);
        vm.prank(signerAddrs[1]);
        allocator.approveAllocation(d.reserve, 2, 1e18, 0);
        assertEq(d.reserve.totalAllocated(), 1e18);
        vm.prank(signerAddrs[2]);
        vm.expectRevert("stale nonce");
        allocator.approveAllocation(d.reserve, 2, 1e18, 0);
    }

    function test_upgradedMinerCannotPullUnallocatedReserve() public {
        fund(100_000e18);
        DrainingMiner malicious = new DrainingMiner();
        vm.prank(address(d.timelock));
        miner.upgradeToAndCall(address(malicious), "");
        toEpochEnd(2);
        address recipient = makeAddr("malicious-recipient");
        DrainingMiner(address(miner)).drain(2, recipient);
        assertEq(d.token.balanceOf(recipient), 100_000e18);
        assertEq(d.reserve.available(), RESERVE - 100_000e18);
        assertEq(d.reserve.totalAllocated(), 100_000e18);
        assertEq(d.token.allowance(address(d.reserve), address(d.vault)), 0);
    }
}
