// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IPetRegistry} from "./interfaces/IPetRegistry.sol";

/// @notice Retire game tokens after a death to pass part of the fallen pet's traits and level to its replacement.
/// Looks and level only: the mining multiplier is never inherited. Not upgradeable.
contract Lineage {
    using SafeERC20 for IERC20;

    uint16 public constant MAX_BPS = 3_000;
    address public constant TOKEN_SINK = 0x000000000000000000000000000000000000dEaD;

    IPetRegistry public immutable registry;
    IERC20 public immutable token;
    /// Tokens retired per basis point of inheritance. Transfers to the sink do not reduce totalSupply.
    uint256 public immutable costPerBps;
    /// How long after its hatch a new pet can still take an inheritance.
    uint256 public immutable window;

    mapping(uint256 petId => uint256 parentId) public parentOf;
    mapping(uint256 petId => uint16 bps) public inheritedBps;
    mapping(uint256 deadPetId => bool) public passedOn;

    event Inherited(uint256 indexed parentId, uint256 indexed petId, uint16 bps, uint256 burned);

    error NotDead();
    error NotAlive();
    error NotSameAccount();
    error NotOwner();
    error AlreadyInherited();
    error AlreadyPassedOn();
    error TooLate();
    error NothingBurned();
    error NotPrevious();
    error BadConfig();

    constructor(IPetRegistry registry_, IERC20 token_, uint256 costPerBps_, uint256 window_) {
        if (address(registry_) == address(0) || address(token_) == address(0) || costPerBps_ == 0 || window_ == 0) {
            revert BadConfig();
        }
        registry = registry_;
        token = token_;
        costPerBps = costPerBps_;
        window = window_;
    }

    function inherit(uint256 deadPetId, uint256 newPetId, uint256 maxBurn) external returns (uint16 bps) {
        IPetRegistry.Pet memory dead = registry.pet(deadPetId);
        IPetRegistry.Pet memory next = registry.pet(newPetId);
        if (dead.bornAt == 0 || dead.diedAt == 0) revert NotDead();
        if (next.bornAt == 0 || next.diedAt != 0) revert NotAlive();
        if (dead.hlAccount != next.hlAccount) revert NotSameAccount();
        if (registry.previous(newPetId) != deadPetId) revert NotPrevious();
        if (msg.sender != next.owner) revert NotOwner();
        if (parentOf[newPetId] != 0) revert AlreadyInherited();
        if (passedOn[deadPetId]) revert AlreadyPassedOn();
        if (block.timestamp > next.bornAt + window) revert TooLate();

        uint256 want = maxBurn / costPerBps;
        bps = want > MAX_BPS ? MAX_BPS : uint16(want);
        if (bps == 0) revert NothingBurned();
        uint256 burn = uint256(bps) * costPerBps;

        parentOf[newPetId] = deadPetId;
        inheritedBps[newPetId] = bps;
        passedOn[deadPetId] = true;
        token.safeTransferFrom(msg.sender, TOKEN_SINK, burn);
        emit Inherited(deadPetId, newPetId, bps, burn);
    }
}
