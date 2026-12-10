// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IGravestone, IRelicRenderer} from "./interfaces/IPetRegistry.sol";

/// @notice A relic for every pet that went down. Soulbound (ERC-5192): minted by the registry to the pet's owner and
/// never transferable. The token id is the pet id. Only the art can change: the renderer is a separate contract the
/// owner (the timelock) may replace; the record itself cannot.
contract Gravestone is ERC721, Ownable, IGravestone {
    address public immutable registry;
    IRelicRenderer public renderer;
    mapping(uint256 petId => Relic) internal _relics;

    event Locked(uint256 tokenId);
    event RendererSet(address renderer);
    event BatchMetadataUpdate(uint256 fromTokenId, uint256 toTokenId);

    error NotRegistry();
    error Soulbound();
    error BadConfig();

    constructor(address registry_, IRelicRenderer renderer_, address owner_)
        ERC721("Perpimons Relic", "RELIC")
        Ownable(owner_)
    {
        if (registry_ == address(0) || address(renderer_) == address(0)) {
            revert BadConfig();
        }
        registry = registry_;
        renderer = renderer_;
        emit RendererSet(address(renderer_));
    }

    function mint(address to, Relic calldata r) external {
        if (msg.sender != registry) revert NotRegistry();
        _relics[r.petId] = r;
        // Not _safeMint: a receiver that refuses the token must not be able to stop its own pet's death.
        _mint(to, r.petId);
        emit Locked(r.petId);
    }

    function relic(uint256 petId) external view returns (Relic memory) {
        _requireOwned(petId);
        return _relics[petId];
    }

    function locked(uint256 tokenId) external view returns (bool) {
        _requireOwned(tokenId);
        return true;
    }

    function tokenURI(uint256 tokenId) public view override returns (string memory) {
        _requireOwned(tokenId);
        return renderer.tokenURI(_relics[tokenId]);
    }

    function setRenderer(IRelicRenderer renderer_) external onlyOwner {
        if (address(renderer_) == address(0)) revert BadConfig();
        renderer = renderer_;
        emit RendererSet(address(renderer_));
        emit BatchMetadataUpdate(0, type(uint256).max);
    }

    /// @dev ERC-5192 (soulbound) and ERC-4906 (metadata updates).
    function supportsInterface(bytes4 id) public view override returns (bool) {
        return id == 0xb45a3c0e || id == 0x49064906 || super.supportsInterface(id);
    }

    function approve(address, uint256) public pure override {
        revert Soulbound();
    }

    function setApprovalForAll(address, bool) public pure override {
        revert Soulbound();
    }

    function _update(address to, uint256 tokenId, address auth) internal override returns (address) {
        if (_ownerOf(tokenId) != address(0)) revert Soulbound();
        return super._update(to, tokenId, auth);
    }
}
