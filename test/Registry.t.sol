// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Base} from "./Base.t.sol";
import {PetRegistry} from "../src/PetRegistry.sol";
import {IPetRegistry} from "../src/interfaces/IPetRegistry.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";

contract RegistryTest is Base {
    uint256 internal alice = 0xA11CE;

    function test_hatch() public {
        uint256 id = hatch(alice);
        (uint256 petId, IPetRegistry.Pet memory p) = registry.petOf(vm.addr(alice));
        assertEq(petId, id);
        assertEq(p.hlAccount, vm.addr(alice));
        assertEq(p.bornAt, block.timestamp);
        assertEq(p.diedAt, 0);
        assertFalse(p.agent);
    }

    function test_hatchNeedsTheAccountsSignature() public {
        address hl = vm.addr(alice);
        bytes memory sig = hatchSig(0xB0B, hl, false, block.timestamp + 1);
        vm.expectRevert(PetRegistry.BadSignature.selector);
        registry.hatch(hl, hl, false, block.timestamp + 1, sig);
    }

    function test_hatchSignatureCannotBeReplayed() public {
        address hl = vm.addr(alice);
        uint256 deadline = block.timestamp + 1 days;
        bytes memory sig = hatchSig(alice, hl, false, deadline);
        registry.hatch(hl, hl, false, deadline, sig);
        kill(1, uint64(block.timestamp));
        vm.warp(deadline);
        vm.expectRevert(PetRegistry.BadSignature.selector);
        registry.hatch(hl, hl, false, deadline, sig);
    }

    function test_hatchExpires() public {
        address hl = vm.addr(alice);
        bytes memory sig = hatchSig(alice, hl, false, block.timestamp);
        vm.warp(block.timestamp + 1);
        vm.expectRevert(PetRegistry.Expired.selector);
        registry.hatch(hl, hl, false, block.timestamp - 1, sig);
    }

    function test_onePetPerAccount() public {
        hatch(alice);
        address hl = vm.addr(alice);
        bytes memory sig = hatchSig(alice, hl, false, block.timestamp + 1);
        vm.expectRevert(PetRegistry.PetAlive.selector);
        registry.hatch(hl, hl, false, block.timestamp + 1, sig);
    }

    function test_newEggAfterCooldown() public {
        hatch(alice);
        vm.warp(block.timestamp + 10 days);
        kill(1, uint64(block.timestamp - 2 hours));
        address hl = vm.addr(alice);
        uint256 deadline = block.timestamp + 1 days;
        bytes memory sig = hatchSig(alice, hl, false, deadline);
        vm.expectRevert(PetRegistry.Cooldown.selector);
        registry.hatch(hl, hl, false, deadline, sig);
        vm.warp(block.timestamp + 22 hours);
        uint256 id = registry.hatch(hl, hl, false, deadline, sig);
        assertEq(id, 2);
        assertEq(registry.deaths(hl), 1);
    }

    function test_agentFlagIsFixedAtHatch() public {
        address hl = vm.addr(alice);
        registry.hatch(hl, hl, true, block.timestamp + 1, hatchSig(alice, hl, true, block.timestamp + 1));
        assertTrue(registry.pet(1).agent);
    }

    function test_pauseBlocksOnlyHatches() public {
        hatch(0xB0B);
        vm.prank(guardian);
        registry.pause();
        address hl = vm.addr(alice);
        bytes memory sig = hatchSig(alice, hl, false, block.timestamp + 1);
        vm.expectRevert(PausableUpgradeable.EnforcedPause.selector);
        registry.hatch(hl, hl, false, block.timestamp + 1, sig);
        kill(1, uint64(block.timestamp));
        toEpochEnd(0);
        applySnapshot(0, bytes32(uint256(1)), bytes32(uint256(2)), 1);
    }

    function test_onlyGuardianPauses() public {
        vm.expectRevert(PetRegistry.NotGuardian.selector);
        registry.pause();
    }

    function test_killNeedsThreshold() public {
        hatch(alice);
        PetRegistry.Death memory x =
            PetRegistry.Death(1, uint64(block.timestamp), 100, false, true, "BTC", bytes32(0), 0, 0);
        uint256[] memory one = new uint256[](1);
        one[0] = 1;
        bytes[] memory sigs = attest(deathHash(x), one);
        vm.expectRevert(PetRegistry.BadSignature.selector);
        registry.kill(x, sigs);
    }

    function test_killRefusesDuplicateSigner() public {
        hatch(alice);
        PetRegistry.Death memory x =
            PetRegistry.Death(1, uint64(block.timestamp), 100, false, true, "BTC", bytes32(0), 0, 0);
        uint256[] memory dup = new uint256[](2);
        bytes[] memory sigs = attest(deathHash(x), dup);
        vm.expectRevert(PetRegistry.BadSignature.selector);
        registry.kill(x, sigs);
    }

    function test_killRefusesTamperedEpitaph() public {
        hatch(alice);
        PetRegistry.Death memory x =
            PetRegistry.Death(1, uint64(block.timestamp), 100, false, true, "BTC", bytes32(0), 0, 0);
        bytes[] memory sigs = attest(deathHash(x), two());
        x.leverageX10 = 10;
        vm.expectRevert(PetRegistry.BadSignature.selector);
        registry.kill(x, sigs);
    }

    function test_killMintsRelicAndCannotRepeat() public {
        hatch(alice);
        vm.warp(block.timestamp + 3 days);
        kill(1, uint64(block.timestamp - 1 hours));
        assertEq(d.gravestone.ownerOf(1), vm.addr(alice));
        assertEq(registry.pet(1).diedAt, block.timestamp - 1 hours);
        PetRegistry.Death memory x =
            PetRegistry.Death(1, uint64(block.timestamp), 1, true, false, "ETH", bytes32(0), 0, 0);
        bytes[] memory sigs = attest(deathHash(x), two());
        vm.expectRevert(PetRegistry.PetDead.selector);
        registry.kill(x, sigs);
    }

    function test_deathBeforeBirthIsRefused() public {
        vm.warp(block.timestamp + 1 days);
        hatch(alice);
        PetRegistry.Death memory x =
            PetRegistry.Death(1, uint64(block.timestamp - 1), 1, true, false, "ETH", bytes32(0), 0, 0);
        bytes[] memory sigs = attest(deathHash(x), two());
        vm.expectRevert(PetRegistry.BadDeath.selector);
        registry.kill(x, sigs);
    }

    function test_snapshotOnlyAfterClose() public {
        vm.expectRevert(PetRegistry.EpochOpen.selector);
        registry.applySnapshot(0, bytes32(0), bytes32(0), 0, new bytes[](0));
    }

    function test_snapshotOnceUnlessDisputed() public {
        toEpochEnd(0);
        applySnapshot(0, bytes32(uint256(1)), bytes32(uint256(2)), 10);
        bytes[] memory sigs = attest(snapshotHash(0, bytes32(uint256(3)), bytes32(uint256(4)), 10), two());
        vm.expectRevert(PetRegistry.SnapshotExists.selector);
        registry.applySnapshot(0, bytes32(uint256(3)), bytes32(uint256(4)), 10, sigs);

        vm.prank(guardian);
        registry.dispute(0);
        assertFalse(registry.finalized(0));
        sigs = attest(snapshotHash(0, bytes32(uint256(3)), bytes32(uint256(4)), 10), two());
        registry.applySnapshot(0, bytes32(uint256(3)), bytes32(uint256(4)), 10, sigs);
        assertEq(registry.snapshot(0).pointsRoot, bytes32(uint256(3)));
        vm.warp(block.timestamp + 1 days);
        assertTrue(registry.finalized(0));
    }

    function test_disputeOnlyInsideWindow() public {
        toEpochEnd(0);
        applySnapshot(0, bytes32(uint256(1)), bytes32(uint256(2)), 10);
        vm.warp(block.timestamp + 1 days);
        vm.prank(guardian);
        vm.expectRevert(PetRegistry.NotDisputable.selector);
        registry.dispute(0);
    }

    function test_syncPetFromStateRoot() public {
        uint256 id = hatch(alice);
        hatch(0xB0B);
        bytes32[] memory leaves = new bytes32[](2);
        leaves[0] = keccak256(
            bytes.concat(
                keccak256(abi.encode(uint256(0), id, uint32(1), uint16(1), uint16(1), uint16(8000), uint16(120)))
            )
        );
        leaves[1] = keccak256(
            bytes.concat(
                keccak256(abi.encode(uint256(0), uint256(2), uint32(0), uint16(0), uint16(0), uint16(10000), uint16(0)))
            )
        );
        (bytes32 root, bytes32[][] memory proofs) = tree(leaves);
        toEpochEnd(0);
        applySnapshot(0, bytes32(0), root, 0);

        vm.expectRevert(PetRegistry.NotFinal.selector);
        registry.syncPet(0, id, 1, 1, 1, 8000, 120, proofs[0]);
        vm.warp(block.timestamp + 1 days);

        vm.expectRevert(PetRegistry.BadProof.selector);
        registry.syncPet(0, id, 2, 1, 1, 8000, 120, proofs[0]);

        registry.syncPet(0, id, 1, 1, 1, 8000, 120, proofs[0]);
        IPetRegistry.Pet memory p = registry.pet(id);
        assertEq(p.streakDays, 1);
        assertEq(p.healthBps, 8000);
        assertEq(p.syncedEpoch, 1);

        vm.expectRevert(PetRegistry.Stale.selector);
        registry.syncPet(0, id, 1, 1, 1, 8000, 120, proofs[0]);
    }

    function test_aRecordedDeathCannotBeRolledBackByAnOlderDay() public {
        uint256 id = hatch(alice);
        hatch(0xB0B);
        bytes32[] memory leaves = new bytes32[](2);
        leaves[0] = keccak256(
            bytes.concat(
                keccak256(abi.encode(uint256(0), id, uint32(1), uint16(1), uint16(1), uint16(8000), uint16(120)))
            )
        );
        leaves[1] = keccak256(
            bytes.concat(
                keccak256(abi.encode(uint256(0), uint256(2), uint32(0), uint16(0), uint16(0), uint16(10000), uint16(0)))
            )
        );
        (bytes32 root, bytes32[][] memory proofs) = tree(leaves);
        toEpochEnd(0);
        applySnapshot(0, bytes32(0), root, 0);
        vm.warp(block.timestamp + 1 days);

        kill(id, uint64(block.timestamp));
        vm.expectRevert(PetRegistry.PetDead.selector);
        registry.syncPet(0, id, 1, 1, 1, 8000, 120, proofs[0]);
        IPetRegistry.Pet memory p = registry.pet(id);
        assertEq(p.streakDays, 3);
        assertEq(p.peakLevel, 2);
    }

    function test_disputedRootCannotBeReplayed() public {
        toEpochEnd(0);
        bytes32 bad = bytes32(uint256(1));
        bytes[] memory old = attest(snapshotHash(0, bad, bytes32(0), 10), two());
        registry.applySnapshot(0, bad, bytes32(0), 10, old);
        vm.prank(guardian);
        registry.dispute(0);
        vm.expectRevert(PetRegistry.BadSignature.selector);
        registry.applySnapshot(0, bad, bytes32(0), 10, old);
        applySnapshot(0, bytes32(uint256(7)), bytes32(0), 10);
        assertEq(registry.snapshot(0).pointsRoot, bytes32(uint256(7)));
        assertEq(registry.revision(0), 1);
    }

    function test_mistakenDisputeCanBeUndoneByReSigningTheSameRoot() public {
        toEpochEnd(0);
        applySnapshot(0, bytes32(uint256(1)), bytes32(0), 10);
        vm.prank(guardian);
        registry.dispute(0);
        applySnapshot(0, bytes32(uint256(1)), bytes32(0), 10);
        vm.warp(block.timestamp + 1 days);
        assertTrue(registry.finalized(0));
    }

    function test_changingTheWindowNeverReopensAnEpoch() public {
        toEpochEnd(0);
        applySnapshot(0, bytes32(uint256(1)), bytes32(0), 10);
        vm.warp(block.timestamp + 1 days);
        assertTrue(registry.finalized(0));
        vm.prank(address(d.timelock));
        registry.setChallengeWindow(3 days);
        assertTrue(registry.finalized(0));
        vm.prank(guardian);
        vm.expectRevert(PetRegistry.NotDisputable.selector);
        registry.dispute(0);
        vm.startPrank(address(d.timelock));
        vm.expectRevert(PetRegistry.BadWindow.selector);
        registry.setChallengeWindow(0);
        vm.expectRevert(PetRegistry.BadWindow.selector);
        registry.setChallengeWindow(8 days);
        vm.stopPrank();
    }

    function test_rootWithoutPointsIsRefused() public {
        toEpochEnd(0);
        bytes[] memory sigs = attest(snapshotHash(0, bytes32(uint256(1)), bytes32(0), 0), two());
        vm.expectRevert(PetRegistry.BadSnapshot.selector);
        registry.applySnapshot(0, bytes32(uint256(1)), bytes32(0), 0, sigs);
    }

    function test_aRefusingOwnerCannotStopItsPetsDeath() public {
        Refuser r = new Refuser();
        address hl = vm.addr(alice);
        registry.hatch(
            hl, address(r), false, block.timestamp + 1, hatchSig(alice, address(r), false, block.timestamp + 1)
        );
        kill(1, uint64(block.timestamp));
        assertEq(d.gravestone.ownerOf(1), address(r));
    }

    function test_hatchNeedsAnOwnerAndAShortDeadline() public {
        address hl = vm.addr(alice);
        bytes memory sig = hatchSig(alice, address(0), false, block.timestamp + 1);
        vm.expectRevert(PetRegistry.BadOwner.selector);
        registry.hatch(hl, address(0), false, block.timestamp + 1, sig);
        uint256 far = block.timestamp + 2 days;
        sig = hatchSig(alice, hl, false, far);
        vm.expectRevert(PetRegistry.Expired.selector);
        registry.hatch(hl, hl, false, far, sig);
    }

    function test_cancelHatchVoidsHandedOutSignatures() public {
        address hl = vm.addr(alice);
        bytes memory sig = hatchSig(alice, hl, false, block.timestamp + 1 hours);
        vm.prank(hl);
        registry.cancelHatch();
        vm.expectRevert(PetRegistry.BadSignature.selector);
        registry.hatch(hl, hl, false, block.timestamp + 1 hours, sig);
    }

    function test_relicKeepsTheAttestedDaysAndPeak() public {
        hatch(alice);
        kill(1, uint64(block.timestamp));
        assertEq(d.gravestone.relic(1).streakDays, 3);
        assertEq(d.gravestone.relic(1).peakLevel, 2);
        assertEq(registry.pet(1).streakDays, 3);
    }

    function test_previousPetIsRecorded() public {
        hatch(alice);
        kill(1, uint64(block.timestamp));
        vm.warp(block.timestamp + 1 days);
        uint256 next = hatch(alice);
        assertEq(registry.previous(next), 1);
        assertEq(registry.previous(1), 0);
    }

    function test_setSignersOnlyThroughTimelock() public {
        vm.expectRevert();
        registry.setSigners(signerAddrs, 1);
        address[] memory none = new address[](0);
        vm.prank(address(d.timelock));
        vm.expectRevert(PetRegistry.BadSigners.selector);
        registry.setSigners(none, 0);
    }
}

contract Refuser {
    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        revert("no");
    }
}
