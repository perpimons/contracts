// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {Ownable2StepUpgradeable} from "@openzeppelin/contracts-upgradeable/access/Ownable2StepUpgradeable.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {IPetRegistry} from "./interfaces/IPetRegistry.sol";
import {IRewardReserve} from "./interfaces/IRewardReserve.sol";
import {IRewardVault} from "./interfaces/IRewardVault.sol";

/// @notice Pays each epoch's emission pro rata to points, against the registry's finalized points root. Pulls an
/// epoch's emission from the vault on its first claim, and never pays out more than it pulled for that epoch.
/// Claims stay open for CLAIM_WINDOW; after that, anyone can return the epoch's unpaid balance to the reserve with
/// `recycle`.
contract SurvivalMiner is Initializable, UUPSUpgradeable, Ownable2StepUpgradeable, PausableUpgradeable {
    using SafeERC20 for IERC20;

    struct Claim {
        uint256 epoch;
        uint256 petId;
        address owner;
        uint256 points;
        bytes32[] proof;
    }

    /// Counted from when the epoch's claims open, so a late or re-posted snapshot never shortens it. Time spent paused
    /// is added on top, so a pause can delay claims but never run out their window.
    uint256 public constant CLAIM_WINDOW = 30 days;

    IPetRegistry public registry;
    IRewardVault public vault;
    IERC20 public token;
    address public guardian;

    mapping(uint256 epoch => uint256) public emission;
    mapping(uint256 epoch => uint256) public claimedIn;
    mapping(uint256 epoch => mapping(uint256 petId => bool)) public claimed;
    uint256 public totalClaimed;

    IRewardReserve public reserve;
    mapping(uint256 epoch => uint256) public claimedPoints;
    mapping(uint256 epoch => bool) public recycled;
    uint256 public totalRecycled;
    /// Seconds spent paused across completed pauses, and when the current pause began.
    uint256 public pausedFor;
    uint256 public pausedSince;

    event Claimed(uint256 indexed epoch, uint256 indexed petId, address indexed owner, uint256 points, uint256 amount);
    event Recycled(uint256 indexed epoch, uint256 amount);
    event GuardianSet(address guardian);

    error NotFinal();
    error AlreadyClaimed();
    error BadProof();
    error WrongOwner();
    error DeadBeforeClose();
    error OverEmission();
    error NotGuardian();
    error InexactTransfer();
    error ClaimsClosed();
    error NotRecyclable();
    error BadConfig();

    modifier onlyGuardian() {
        if (msg.sender != guardian) revert NotGuardian();
        _;
    }

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(
        address owner_,
        address guardian_,
        IPetRegistry registry_,
        IRewardVault vault_,
        IRewardReserve reserve_
    ) external initializer {
        if (address(registry_) == address(0) || address(vault_) == address(0) || address(reserve_) == address(0)) {
            revert BadConfig();
        }
        __Ownable_init(owner_);
        __Pausable_init();
        registry = registry_;
        vault = vault_;
        token = vault_.token();
        guardian = guardian_;
        reserve = reserve_;
        emit GuardianSet(guardian_);
    }

    function claim(uint256 epoch, uint256 petId, address owner_, uint256 points, bytes32[] calldata proof)
        public
        whenNotPaused
        returns (uint256 amount)
    {
        if (!registry.finalized(epoch)) revert NotFinal();
        if (claimed[epoch][petId]) revert AlreadyClaimed();
        IPetRegistry.Snapshot memory s = registry.snapshot(epoch);
        if (recycled[epoch] || block.timestamp >= claimDeadline(epoch)) revert ClaimsClosed();
        bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(epoch, petId, owner_, points))));
        if (!MerkleProof.verifyCalldata(proof, s.pointsRoot, leaf)) revert BadProof();

        IPetRegistry.Pet memory p = registry.pet(petId);
        if (p.owner != owner_) revert WrongOwner();
        if (p.diedAt != 0 && p.diedAt < registry.epochEnd(epoch)) revert DeadBeforeClose();

        if (!vault.released(epoch)) emission[epoch] = vault.release(epoch);
        amount = emission[epoch] * points / s.totalPoints;
        if (claimedIn[epoch] + amount > emission[epoch]) revert OverEmission();

        claimed[epoch][petId] = true;
        claimedPoints[epoch] += points;
        claimedIn[epoch] += amount;
        totalClaimed += amount;
        if (amount != 0) {
            uint256 beforeBalance = token.balanceOf(address(this));
            uint256 beforeRecipient = token.balanceOf(owner_);
            token.safeTransfer(owner_, amount);
            if (
                token.balanceOf(address(this)) + amount != beforeBalance
                    || token.balanceOf(owner_) != beforeRecipient + amount
            ) revert InexactTransfer();
        }
        emit Claimed(epoch, petId, owner_, points, amount);
    }

    function claimMany(Claim[] calldata claims) external returns (uint256 total) {
        for (uint256 i; i < claims.length; ++i) {
            Claim calldata c = claims[i];
            // Someone may have claimed one of these first, or its window may have closed while the batch was
            // waiting; neither must sink the rest of the batch.
            if (claimed[c.epoch][c.petId] || claimsClosed(c.epoch)) continue;
            total += claim(c.epoch, c.petId, c.owner, c.points, c.proof);
        }
    }

    /// Claims for the epoch are refused from this time on. Zero until its snapshot is posted. Every pause so far, and
    /// the current one, pushes it back; that can lengthen a window but never shortens one.
    function claimDeadline(uint256 epoch) public view returns (uint256) {
        uint256 finalAt = registry.snapshot(epoch).finalAt;
        if (finalAt == 0) return 0;
        return finalAt + CLAIM_WINDOW + pausedFor + (paused() ? block.timestamp - pausedSince : 0);
    }

    function claimsClosed(uint256 epoch) public view returns (bool) {
        uint256 deadline = claimDeadline(epoch);
        return recycled[epoch] || (deadline != 0 && block.timestamp >= deadline);
    }

    /// Once an epoch's snapshot is final, its unpaid balance can return when nobody is left to claim it: the epoch
    /// has no points, every point was claimed, or its claim window has passed.
    function recyclable(uint256 epoch) public view returns (bool) {
        if (recycled[epoch] || !registry.finalized(epoch)) return false;
        IPetRegistry.Snapshot memory s = registry.snapshot(epoch);
        return s.totalPoints == 0 || claimedPoints[epoch] == s.totalPoints || block.timestamp >= claimDeadline(epoch);
    }

    /// @notice Returns what an epoch did not pay out, rounding dust included, to the reserve, where it can fund
    /// later epochs under the same cap. Anyone may call it: the destination is fixed and the amount is the
    /// epoch's own unpaid balance.
    function recycle(uint256 epoch) external whenNotPaused returns (uint256 amount) {
        if (!recyclable(epoch)) revert NotRecyclable();
        recycled[epoch] = true;
        if (!vault.released(epoch)) emission[epoch] = vault.release(epoch);
        amount = emission[epoch] - claimedIn[epoch];
        totalRecycled += amount;
        if (amount != 0) {
            uint256 beforeBalance = token.balanceOf(address(this));
            token.forceApprove(address(reserve), amount);
            reserve.deposit(amount);
            if (
                token.balanceOf(address(this)) + amount != beforeBalance
                    || token.allowance(address(this), address(reserve)) != 0
            ) {
                revert InexactTransfer();
            }
        }
        emit Recycled(epoch, amount);
    }

    function setGuardian(address guardian_) external onlyOwner {
        guardian = guardian_;
        emit GuardianSet(guardian_);
    }

    function pause() external onlyGuardian {
        _pause();
        pausedSince = block.timestamp;
    }

    function unpause() external onlyGuardian {
        _unpause();
        pausedFor += block.timestamp - pausedSince;
        pausedSince = 0;
    }

    function _authorizeUpgrade(address) internal override onlyOwner {}
}
