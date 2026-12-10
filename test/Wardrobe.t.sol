// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Base} from "./Base.t.sol";
import {Wardrobe} from "../src/Wardrobe.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

contract Dollar is ERC20 {
    constructor() ERC20("Dollar", "USD") {}

    function mint(address to, uint256 v) external {
        _mint(to, v);
    }
}

contract WardrobeTest is Base {
    Wardrobe internal w;
    Dollar internal usd;
    uint256 internal alice = 0xA11CE;
    address internal hl;
    uint256 internal pet;

    function setUp() public override {
        super.setUp();
        w = new Wardrobe(registry, d.token, treasury, address(d.timelock));
        usd = new Dollar();
        hl = vm.addr(alice);
        pet = hatch(alice);
        usd.mint(hl, 1_000e6);
        vm.prank(treasury);
        d.token.transfer(hl, 10_000e18);
        vm.startPrank(hl);
        usd.approve(address(w), type(uint256).max);
        d.token.approve(address(w), type(uint256).max);
        vm.stopPrank();
    }

    function list(address currency, uint256 price, uint32 supply) internal returns (uint256 id) {
        vm.prank(address(d.timelock));
        id = w.list(currency, price, supply);
    }

    function test_gameTokenSkinsRetireTokensWithoutChangingSupply() public {
        uint256 id = list(address(d.token), 1_000e18, 10);
        uint256 supply = d.token.totalSupply();
        vm.prank(hl);
        w.buy(pet, id);
        assertEq(d.token.totalSupply(), supply);
        assertEq(d.token.balanceOf(w.TOKEN_SINK()), 1_000e18);
        assertEq(d.token.balanceOf(hl), 9_000e18);
        assertEq(w.equipped(pet), id);
        assertTrue(w.owns(pet, id));
    }

    function test_dollarSkinsGoToTheTreasury() public {
        uint256 id = list(address(usd), 25e6, 10);
        vm.prank(hl);
        w.buy(pet, id);
        assertEq(usd.balanceOf(treasury), 25e6);
    }

    function test_supplyIsCapped() public {
        uint256 id = list(address(usd), 1e6, 1);
        vm.prank(hl);
        w.buy(pet, id);
        uint256 bob = hatch(0xB0B);
        usd.mint(vm.addr(0xB0B), 1e6);
        vm.startPrank(vm.addr(0xB0B));
        usd.approve(address(w), 1e6);
        vm.expectRevert(Wardrobe.SoldOut.selector);
        w.buy(bob, id);
        vm.stopPrank();
    }

    function test_onlyTheOwnerOfALivingPetCanBuy() public {
        uint256 id = list(address(usd), 1e6, 10);
        vm.expectRevert(Wardrobe.NotOwner.selector);
        w.buy(pet, id);
        kill(pet, uint64(block.timestamp));
        vm.prank(hl);
        vm.expectRevert(Wardrobe.PetGone.selector);
        w.buy(pet, id);
    }

    function test_retiredSkinsAreNotForSale() public {
        uint256 id = list(address(usd), 1e6, 10);
        vm.prank(address(d.timelock));
        w.setActive(id, false);
        vm.prank(hl);
        vm.expectRevert(Wardrobe.NotForSale.selector);
        w.buy(pet, id);
        vm.expectRevert();
        w.list(address(usd), 1, 1);
    }

    function test_onlyBuyableSkinsCanBeListedOrToggled() public {
        vm.startPrank(address(d.timelock));
        vm.expectRevert(Wardrobe.BadConfig.selector);
        w.list(makeAddr("no code"), 1e6, 10);
        vm.expectRevert(Wardrobe.BadConfig.selector);
        w.list(address(usd), 1e6, 0);
        vm.expectRevert(Wardrobe.NoSkin.selector);
        w.setActive(1, false);
        vm.stopPrank();
    }

    function test_aPetCannotBuyTheSameSkinTwice() public {
        uint256 id = list(address(usd), 1e6, 10);
        vm.startPrank(hl);
        w.buy(pet, id);
        vm.expectRevert(Wardrobe.AlreadyOwned.selector);
        w.buy(pet, id);
        vm.stopPrank();
    }

    function test_equipOnlyWhatThePetOwns() public {
        uint256 a = list(address(usd), 1e6, 10);
        uint256 b = list(address(usd), 1e6, 10);
        vm.startPrank(hl);
        w.buy(pet, a);
        vm.expectRevert(Wardrobe.NotOwned.selector);
        w.equip(pet, b);
        w.equip(pet, 0);
        assertEq(w.equipped(pet), 0);
        w.equip(pet, a);
        assertEq(w.equipped(pet), a);
        vm.stopPrank();
    }
}
