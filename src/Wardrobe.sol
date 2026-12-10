// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IPetRegistry} from "./interfaces/IPetRegistry.sol";

/// @notice Cosmetic skins for living pets. Paid in the game token, which goes to a dead address, or in another token,
/// which goes to the treasury. Looks only: a skin never touches mining. The owner (the timelock) lists and retires skins.
contract Wardrobe is Ownable {
    using SafeERC20 for IERC20;

    address public constant TOKEN_SINK = 0x000000000000000000000000000000000000dEaD;

    struct Skin {
        address currency;
        uint256 price;
        uint32 supply;
        uint32 sold;
        bool active;
    }

    IPetRegistry public immutable registry;
    IERC20 public immutable gameToken;
    address public immutable treasury;

    uint256 public skinCount;
    mapping(uint256 skinId => Skin) public skins;
    mapping(uint256 petId => mapping(uint256 skinId => bool)) public owns;
    mapping(uint256 petId => uint256 skinId) public equipped;

    event Listed(uint256 indexed skinId, address currency, uint256 price, uint32 supply);
    event ActiveSet(uint256 indexed skinId, bool active);
    event Bought(uint256 indexed petId, uint256 indexed skinId, address buyer, uint256 price);
    event Equipped(uint256 indexed petId, uint256 skinId);

    error NotOwner();
    error PetGone();
    error NotForSale();
    error SoldOut();
    error NotOwned();
    error AlreadyOwned();
    error BadConfig();
    error NoSkin();

    constructor(IPetRegistry registry_, IERC20 gameToken_, address treasury_, address owner_) Ownable(owner_) {
        if (address(registry_) == address(0) || address(gameToken_) == address(0) || treasury_ == address(0)) {
            revert BadConfig();
        }
        registry = registry_;
        gameToken = gameToken_;
        treasury = treasury_;
    }

    function list(address currency, uint256 price, uint32 supply) external onlyOwner returns (uint256 skinId) {
        if (currency.code.length == 0 || supply == 0) revert BadConfig();
        skinId = ++skinCount;
        skins[skinId] = Skin(currency, price, supply, 0, true);
        emit Listed(skinId, currency, price, supply);
    }

    function setActive(uint256 skinId, bool active) external onlyOwner {
        if (skinId == 0 || skinId > skinCount) revert NoSkin();
        skins[skinId].active = active;
        emit ActiveSet(skinId, active);
    }

    function buy(uint256 petId, uint256 skinId) external {
        _checkPetOwner(petId);
        Skin storage s = skins[skinId];
        if (!s.active) revert NotForSale();
        if (owns[petId][skinId]) revert AlreadyOwned();
        if (s.sold >= s.supply) revert SoldOut();
        s.sold += 1;
        owns[petId][skinId] = true;
        equipped[petId] = skinId;
        if (s.currency == address(gameToken)) gameToken.safeTransferFrom(msg.sender, TOKEN_SINK, s.price);
        else IERC20(s.currency).safeTransferFrom(msg.sender, treasury, s.price);
        emit Bought(petId, skinId, msg.sender, s.price);
        emit Equipped(petId, skinId);
    }

    /// @notice Skin 0 takes the skin off.
    function equip(uint256 petId, uint256 skinId) external {
        _checkPetOwner(petId);
        if (skinId != 0 && !owns[petId][skinId]) revert NotOwned();
        equipped[petId] = skinId;
        emit Equipped(petId, skinId);
    }

    function _checkPetOwner(uint256 petId) internal view {
        IPetRegistry.Pet memory p = registry.pet(petId);
        if (p.owner != msg.sender) revert NotOwner();
        if (p.diedAt != 0) revert PetGone();
    }
}
