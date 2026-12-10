// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Base} from "./Base.t.sol";
import {Deployment} from "../script/Deploy.s.sol";

/// Drives the system through random hatches, deaths, epochs, claims and recycles.
contract Handler is Base {
    uint256 public epoch;
    uint256[] public keys;
    uint256 public deadPaid;

    struct Pending {
        uint256 epoch;
        uint256 petId;
        address owner;
        uint256 points;
        bytes32[] proof;
    }

    Pending[] internal pending;

    constructor(Deployment memory d_, uint256[3] memory sk, address[] memory sa, address g) {
        d = d_;
        registry = d_.registry;
        miner = d_.miner;
        signerKeys = sk;
        signerAddrs = sa;
        guardian = g;
    }

    function setUp() public override {}

    function hatchOne(uint256 seed) external {
        uint256 key = bound(seed, 1, 40);
        (uint256 id,) = registry.petOf(vm.addr(key));
        if (id != 0 && registry.pet(id).diedAt == 0) return;
        if (id != 0 && block.timestamp < registry.pet(id).diedAt + 1 days) return;
        hatch(key);
        keys.push(key);
    }

    function killOne(uint256 seed) external {
        if (registry.petCount() == 0) return;
        uint256 id = bound(seed, 1, registry.petCount());
        if (registry.pet(id).diedAt != 0) return;
        kill(id, uint64(block.timestamp));
    }

    /// Closes the current epoch and posts a root that pays every pet alive at close, sometimes with a short total.
    /// An epoch with nobody alive posts an empty root, which makes its whole budget recyclable once final.
    function closeEpoch(uint256 skew) external {
        uint256 n = registry.petCount();
        toEpochEnd(epoch);
        uint256 alive;
        for (uint256 id = 1; id <= n; ++id) {
            if (registry.pet(id).diedAt == 0) alive++;
        }
        if (alive == 0) {
            applySnapshot(epoch, bytes32(0), bytes32(0), 0);
            epoch++;
            return;
        }
        bytes32[] memory leaves = new bytes32[](alive);
        uint256[] memory ids = new uint256[](alive);
        uint256 total;
        uint256 k;
        for (uint256 id = 1; id <= n; ++id) {
            if (registry.pet(id).diedAt != 0) continue;
            ids[k] = id;
            leaves[k] = pointsLeaf(epoch, id, registry.pet(id).owner, id * 1e6);
            total += id * 1e6;
            k++;
        }
        (bytes32 root, bytes32[][] memory proofs) = tree(leaves);
        uint256 posted = skew % 4 == 0 ? total / 2 + 1 : total;
        applySnapshot(epoch, root, bytes32(0), posted);
        for (uint256 i; i < alive; ++i) {
            pending.push(Pending(epoch, ids[i], registry.pet(ids[i]).owner, ids[i] * 1e6, proofs[i]));
        }
        epoch++;
    }

    function claimOne(uint256 seed) external {
        if (pending.length == 0) return;
        Pending storage p = pending[bound(seed, 0, pending.length - 1)];
        vm.warp(block.timestamp + 1 days);
        bool deadBefore = registry.pet(p.petId).diedAt != 0 && registry.pet(p.petId).diedAt < registry.epochEnd(p.epoch);
        try miner.claim(p.epoch, p.petId, p.owner, p.points, p.proof) returns (uint256) {
            if (deadBefore) deadPaid++;
        } catch {}
    }

    function recycleOne(uint256 seed, uint256 wait) external {
        if (epoch == 0) return;
        vm.warp(block.timestamp + bound(wait, 0, 40 days));
        try miner.recycle(bound(seed, 0, epoch - 1)) returns (uint256) {} catch {}
    }
}

contract InvariantsTest is Base {
    Handler internal h;

    function setUp() public override {
        super.setUp();
        h = new Handler(d, signerKeys, signerAddrs, guardian);
        targetContract(address(h));
        bytes4[] memory sel = new bytes4[](5);
        sel[0] = Handler.hatchOne.selector;
        sel[1] = Handler.killOne.selector;
        sel[2] = Handler.closeEpoch.selector;
        sel[3] = Handler.claimOne.selector;
        sel[4] = Handler.recycleOne.selector;
        targetSelector(FuzzSelector(address(h), sel));
    }

    function invariant_releasedIsClaimedRecycledOrHeld() public view {
        assertLe(miner.totalClaimed() + miner.totalRecycled(), d.vault.totalReleased());
        assertEq(
            d.token.balanceOf(address(miner)), d.vault.totalReleased() - miner.totalClaimed() - miner.totalRecycled()
        );
    }

    function invariant_recycledTokensReachTheReserve() public view {
        assertEq(d.reserve.available(), miner.totalRecycled());
        assertEq(d.reserve.totalDeposited(), miner.totalRecycled());
    }

    function invariant_perEpochClaimsWithinEmission() public view {
        for (uint256 e; e < h.epoch(); ++e) {
            assertLe(miner.claimedIn(e), miner.emission(e));
            if (miner.emission(e) != 0) assertEq(miner.emission(e), d.vault.emissionFor(e));
            if (miner.recycled(e)) assertTrue(d.vault.released(e));
        }
    }

    function invariant_petsDeadBeforeCloseAreNeverPaid() public view {
        assertEq(h.deadPaid(), 0);
    }

    function invariant_supplyIsFixed() public view {
        assertEq(d.token.totalSupply(), SUPPLY);
    }
}
