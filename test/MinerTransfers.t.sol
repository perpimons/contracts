// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Base} from "./Base.t.sol";
import {TestToken} from "./TestToken.sol";
import {RewardReserve} from "../src/RewardReserve.sol";
import {SurvivalMiner} from "../src/SurvivalMiner.sol";

contract ConditionalFeeToken is TestToken {
    address public taxedSender;
    bool public surcharge;

    constructor(uint256 supply) TestToken(supply) {}

    function setFee(address sender, bool chargeExtra) external {
        taxedSender = sender;
        surcharge = chargeExtra;
    }

    function _update(address from, address to, uint256 amount) internal override {
        uint256 fee = from != address(0) && from == taxedSender && to != address(0) ? amount / 100 : 0;
        super._update(from, to, surcharge ? amount : amount - fee);
        if (fee != 0) super._update(from, address(0), fee);
    }
}

contract MinerTransfersTest is Base {
    address internal firstOwner;
    address internal secondOwner;
    bytes32[][] internal firstProofs;
    bytes32[][] internal secondProofs;

    function createToken() internal override returns (TestToken) {
        return new ConditionalFeeToken(SUPPLY);
    }

    function setUp() public override {
        super.setUp();
        hatch(0xA11CE);
        hatch(0xB0B);
        firstOwner = vm.addr(0xA11CE);
        secondOwner = vm.addr(0xB0B);
        bytes32[] memory leaves = new bytes32[](2);
        leaves[0] = pointsLeaf(0, 1, firstOwner, 1);
        leaves[1] = pointsLeaf(0, 2, secondOwner, 1);
        (bytes32 root, bytes32[][] memory proofs) = tree(leaves);
        firstProofs = proofs;
        toEpochEnd(0);
        applySnapshot(0, root, bytes32(0), 2);

        leaves[0] = pointsLeaf(1, 1, firstOwner, 1);
        leaves[1] = pointsLeaf(1, 2, secondOwner, 1);
        (root, proofs) = tree(leaves);
        secondProofs = proofs;
        toEpochEnd(1);
        applySnapshot(1, root, bytes32(0), 2);
        vm.warp(block.timestamp + 1 days);
    }

    function test_transferFeesCannotShortchangeTheReserve() public {
        vm.warp(miner.claimDeadline(0));
        for (uint256 i; i < 2; ++i) {
            ConditionalFeeToken(address(d.token)).setFee(address(miner), i == 1);
            // A short delivery fails the reserve's exact-transfer check; a surcharge exceeds the epoch's balance.
            if (i == 0) vm.expectRevert(RewardReserve.InexactTransfer.selector);
            else vm.expectRevert();
            miner.recycle(0);
            assertFalse(miner.recycled(0));
            assertFalse(d.vault.released(0));
        }
        ConditionalFeeToken(address(d.token)).setFee(address(0), false);
        assertEq(miner.recycle(0), d.vault.emissionFor(0));
        assertEq(d.reserve.available(), d.vault.emissionFor(0));
    }

    function test_recipientFeeRollsBackClaimAndFirstRelease() public {
        ConditionalFeeToken(address(d.token)).setFee(address(miner), false);
        uint256 funded = d.vault.totalFunded();
        vm.expectRevert(SurvivalMiner.InexactTransfer.selector);
        miner.claim(0, 1, firstOwner, 1, firstProofs[0]);

        assertFalse(miner.claimed(0, 1));
        assertEq(miner.claimedIn(0), 0);
        assertEq(miner.totalClaimed(), 0);
        assertEq(miner.emission(0), 0);
        assertFalse(d.vault.released(0));
        assertEq(d.vault.totalReleased(), 0);
        assertEq(d.vault.totalFunded(), funded);
        assertEq(d.token.balanceOf(address(d.vault)), funded);
        assertEq(d.token.balanceOf(address(miner)), 0);
        assertEq(d.token.balanceOf(firstOwner), 0);
        assertEq(d.token.totalSupply(), SUPPLY);
    }

    function test_senderSurchargeCannotSpendAnotherEpochsBacking() public {
        uint256 paid = miner.claim(1, 1, firstOwner, 1, secondProofs[0]);
        uint256 balance = d.token.balanceOf(address(miner));
        uint256 released = d.vault.totalReleased();
        ConditionalFeeToken(address(d.token)).setFee(address(miner), true);
        vm.expectRevert(SurvivalMiner.InexactTransfer.selector);
        miner.claim(0, 1, firstOwner, 1, firstProofs[0]);

        assertFalse(miner.claimed(0, 1));
        assertEq(miner.claimedIn(0), 0);
        assertEq(miner.emission(0), 0);
        assertFalse(d.vault.released(0));
        assertEq(d.vault.totalReleased(), released);
        assertEq(d.token.balanceOf(address(d.vault)), d.vault.emissionFor(0));
        assertEq(d.token.balanceOf(address(miner)), balance);
        assertEq(d.token.balanceOf(firstOwner), paid);
        assertEq(miner.totalClaimed(), paid);
        assertEq(miner.claimedIn(1), paid);
        assertEq(d.token.totalSupply(), SUPPLY);
    }

    function test_recipientFeeCannotConsumeAnAlreadyReleasedBudget() public {
        uint256 paid = miner.claim(0, 1, firstOwner, 1, firstProofs[0]);
        uint256 balance = d.token.balanceOf(address(miner));
        ConditionalFeeToken(address(d.token)).setFee(address(miner), false);
        vm.expectRevert(SurvivalMiner.InexactTransfer.selector);
        miner.claim(0, 2, secondOwner, 1, firstProofs[1]);

        assertTrue(d.vault.released(0));
        assertFalse(miner.claimed(0, 2));
        assertEq(miner.claimedIn(0), paid);
        assertEq(miner.totalClaimed(), paid);
        assertEq(d.token.balanceOf(address(miner)), balance);
        assertEq(d.token.balanceOf(secondOwner), 0);
        assertEq(d.token.totalSupply(), SUPPLY);
    }
}
