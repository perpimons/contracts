// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Base} from "./Base.t.sol";
import {Gravestone} from "../src/Gravestone.sol";
import {Lineage} from "../src/Lineage.sol";
import {RelicRenderer} from "../src/RelicRenderer.sol";
import {IGravestone} from "../src/interfaces/IPetRegistry.sol";

contract RelicsTest is Base {
    uint256 internal alice = 0xA11CE;

    function setUp() public override {
        super.setUp();
        hatch(alice);
        vm.warp(block.timestamp + 40 days);
        kill(1, uint64(block.timestamp - 1 hours));
    }

    function test_relicIsSoulbound() public {
        address hl = vm.addr(alice);
        assertTrue(d.gravestone.locked(1));
        vm.startPrank(hl);
        vm.expectRevert(Gravestone.Soulbound.selector);
        d.gravestone.transferFrom(hl, address(2), 1);
        vm.expectRevert(Gravestone.Soulbound.selector);
        d.gravestone.approve(address(2), 1);
        vm.expectRevert(Gravestone.Soulbound.selector);
        d.gravestone.setApprovalForAll(address(2), true);
        vm.stopPrank();
        assertTrue(d.gravestone.supportsInterface(0xb45a3c0e));
    }

    function test_onlyRegistryMints() public {
        IGravestone.Relic memory r;
        r.petId = 9;
        vm.expectRevert(Gravestone.NotRegistry.selector);
        d.gravestone.mint(address(this), r);
    }

    function test_tokenUriIsOnChainJson() public view {
        string memory uri = d.gravestone.tokenURI(1);
        assertEq(_prefix(uri, 29), "data:application/json;base64,");
        string memory svg = d.renderer.svg(d.gravestone.relic(1));
        assertEq(_prefix(svg, 4), "<svg");
    }

    function test_epitaphReadsTheDeath() public view {
        IGravestone.Relic memory r = d.gravestone.relic(1);
        assertEq(r.coin, bytes32("ETH"));
        assertTrue(r.long);
        assertEq(r.leverageX10, 250);
        string memory svg = d.renderer.svg(r);
        assertTrue(_contains(svg, "ETH long, 25x"));
    }

    function test_hostileCoinNameIsSanitized() public view {
        IGravestone.Relic memory r = d.gravestone.relic(1);
        r.coin = bytes32(bytes('ETH"<script>'));
        string memory svg = d.renderer.svg(r);
        assertFalse(_contains(svg, "<script>"));
        assertTrue(_contains(svg, "ETHscript long"));
    }

    function test_rendererSwapOnlyByTimelock() public {
        RelicRenderer next = new RelicRenderer();
        vm.expectRevert();
        d.gravestone.setRenderer(next);
        vm.prank(address(d.timelock));
        d.gravestone.setRenderer(next);
        assertEq(address(d.gravestone.renderer()), address(next));
        vm.prank(address(d.timelock));
        vm.expectRevert(Gravestone.BadConfig.selector);
        d.gravestone.setRenderer(RelicRenderer(address(0)));
    }

    function test_lineage() public {
        address hl = vm.addr(alice);
        vm.prank(treasury);
        d.token.transfer(hl, 1_000_000e18);
        vm.warp(block.timestamp + 1 days);
        uint256 next = hatch(alice);

        vm.prank(hl);
        d.token.approve(address(d.lineage), type(uint256).max);
        vm.prank(address(0xBEEF));
        vm.expectRevert(Lineage.NotOwner.selector);
        d.lineage.inherit(1, next, 1e24);

        uint256 supplyBefore = d.token.totalSupply();
        vm.prank(hl);
        uint16 bps = d.lineage.inherit(1, next, 1e30);
        assertEq(bps, 3_000);
        assertEq(d.token.totalSupply(), supplyBefore);
        assertEq(d.token.balanceOf(d.lineage.TOKEN_SINK()), 3_000 * 100e18);
        assertEq(d.token.balanceOf(hl), 1_000_000e18 - 3_000 * 100e18);
        assertEq(d.lineage.parentOf(next), 1);

        vm.prank(hl);
        vm.expectRevert(Lineage.AlreadyInherited.selector);
        d.lineage.inherit(1, next, 1e24);
    }

    function test_lineageWindow() public {
        vm.warp(block.timestamp + 1 days);
        uint256 next = hatch(alice);
        vm.warp(block.timestamp + 8 days);
        vm.prank(vm.addr(alice));
        vm.expectRevert(Lineage.TooLate.selector);
        d.lineage.inherit(1, next, 1e24);
    }

    function test_lineageOnlyFromThePetJustLost() public {
        vm.warp(block.timestamp + 1 days);
        uint256 second = hatch(alice);
        kill(second, uint64(block.timestamp));
        vm.warp(block.timestamp + 1 days);
        uint256 third = hatch(alice);
        vm.prank(vm.addr(alice));
        vm.expectRevert(Lineage.NotPrevious.selector);
        d.lineage.inherit(1, third, 1e24);
    }

    function test_rendererSwapAsksMarketplacesToRefresh() public {
        assertTrue(d.gravestone.supportsInterface(0x49064906));
        RelicRenderer next = new RelicRenderer();
        vm.expectEmit(address(d.gravestone));
        emit Gravestone.BatchMetadataUpdate(0, type(uint256).max);
        vm.prank(address(d.timelock));
        d.gravestone.setRenderer(next);
    }

    function test_lineageNeedsSameAccount() public {
        uint256 other = hatch(0xB0B);
        vm.prank(vm.addr(0xB0B));
        vm.expectRevert(Lineage.NotSameAccount.selector);
        d.lineage.inherit(1, other, 1e24);
    }

    function _prefix(string memory s, uint256 n) internal pure returns (string memory) {
        bytes memory b = bytes(s);
        bytes memory out = new bytes(n);
        for (uint256 i; i < n; ++i) {
            out[i] = b[i];
        }
        return string(out);
    }

    function _contains(string memory hay, string memory needle) internal pure returns (bool) {
        bytes memory h = bytes(hay);
        bytes memory n = bytes(needle);
        for (uint256 i; i + n.length <= h.length; ++i) {
            bool ok = true;
            for (uint256 j; j < n.length && ok; ++j) {
                ok = h[i + j] == n[j];
            }
            if (ok) return true;
        }
        return false;
    }
}
