// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {Ownable2StepUpgradeable} from "@openzeppelin/contracts-upgradeable/access/Ownable2StepUpgradeable.sol";
import {PausableUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/PausableUpgradeable.sol";
import {EIP712Upgradeable} from "@openzeppelin/contracts-upgradeable/utils/cryptography/EIP712Upgradeable.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {IPetRegistry, IGravestone} from "./interfaces/IPetRegistry.sol";

/// @notice One live pet per Hyperliquid master account. Hatches are signed by that account; epoch snapshots and
/// deaths are signed by a threshold of attesters, whose roots anyone can recompute from Hyperliquid's public data.
/// Upgradeable by its owner; Deploy makes that owner a timelock with at least a 48-hour delay.
contract PetRegistry is
    IPetRegistry,
    Initializable,
    UUPSUpgradeable,
    Ownable2StepUpgradeable,
    PausableUpgradeable,
    EIP712Upgradeable
{
    struct Death {
        uint256 petId;
        uint64 diedAt;
        uint16 leverageX10;
        bool long;
        bool backstop;
        bytes32 coin;
        /// Hyperliquid hash of the first liquidation fill, so anyone can look the death up.
        bytes32 fillHash;
        /// Days on the road and peak level at death. Attested with the death: the last sync can lag it by an epoch,
        /// and the relic keeps these for good.
        uint32 streakDays;
        uint16 peakLevel;
    }

    bytes32 public constant HATCH_TYPEHASH =
        keccak256("Hatch(address hlAccount,address owner,bool agent,uint256 nonce,uint256 deadline)");
    /// `revision` is burned by every dispute, so signatures over a disputed root can never be posted again.
    bytes32 public constant SNAPSHOT_TYPEHASH =
        keccak256("Snapshot(uint256 epoch,uint256 revision,bytes32 pointsRoot,bytes32 stateRoot,uint256 totalPoints)");
    bytes32 public constant DEATH_TYPEHASH = keccak256(
        "Death(uint256 petId,uint64 diedAt,uint16 leverageX10,bool long,bool backstop,bytes32 coin,bytes32 fillHash,uint32 streakDays,uint16 peakLevel)"
    );

    uint256 public constant EPOCH = 1 days;
    uint256 public constant COOLDOWN = 1 days;
    uint256 public constant MAX_HATCH_DEADLINE = 1 days;
    uint256 public constant MIN_CHALLENGE_WINDOW = 1 hours;
    uint256 public constant MAX_CHALLENGE_WINDOW = 7 days;

    IGravestone public gravestone;
    uint256 public genesis;
    uint256 public challengeWindow;
    address public guardian;
    uint256 public threshold;
    address[] internal _signers;
    mapping(address => bool) public isSigner;

    uint256 public petCount;
    mapping(uint256 petId => Pet) internal _pets;
    mapping(address hlAccount => uint256 petId) public currentPet;
    mapping(address hlAccount => uint256) public hatchNonce;
    mapping(address hlAccount => uint32) public deaths;
    mapping(uint256 epoch => Snapshot) internal _snapshots;
    mapping(uint256 epoch => uint256) public revision;
    /// The pet an account had before this one, 0 for its first. Lineage only passes from here.
    mapping(uint256 petId => uint256) public previous;

    event Hatched(uint256 indexed petId, address indexed hlAccount, address owner, bool agent);
    event Died(uint256 indexed petId, address indexed hlAccount, uint64 diedAt, bytes32 coin, bytes32 fillHash);
    event SnapshotApplied(uint256 indexed epoch, bytes32 pointsRoot, bytes32 stateRoot, uint256 totalPoints);
    event SnapshotDisputed(uint256 indexed epoch);
    event PetSynced(
        uint256 indexed petId,
        uint256 indexed epoch,
        uint32 streakDays,
        uint16 level,
        uint16 peakLevel,
        uint16 healthBps,
        uint16 moodBps
    );
    event HatchCancelled(address indexed hlAccount, uint256 nonce);
    event SignersSet(address[] signers, uint256 threshold);
    event GuardianSet(address guardian);
    event ChallengeWindowSet(uint256 window);

    error Expired();
    error BadSignature();
    error PetAlive();
    error Cooldown();
    error NoPet();
    error PetDead();
    error EpochOpen();
    error SnapshotExists();
    error NotDisputable();
    error NotFinal();
    error Stale();
    error BadProof();
    error BadDeath();
    error NotGuardian();
    error BadSigners();
    error BadOwner();
    error BadWindow();
    error BadSnapshot();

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
        IGravestone gravestone_,
        uint256 genesis_,
        uint256 challengeWindow_,
        address[] calldata signers_,
        uint256 threshold_
    ) external initializer {
        __Ownable_init(owner_);
        __Pausable_init();
        __EIP712_init("Perpimons", "1");
        gravestone = gravestone_;
        genesis = genesis_;
        _setChallengeWindow(challengeWindow_);
        guardian = guardian_;
        emit GuardianSet(guardian_);
        _setSigners(signers_, threshold_);
    }

    function hatch(address hlAccount, address owner_, bool agent, uint256 deadline, bytes calldata signature)
        external
        whenNotPaused
        returns (uint256 petId)
    {
        if (block.timestamp > deadline || deadline > block.timestamp + MAX_HATCH_DEADLINE) revert Expired();
        if (owner_ == address(0)) revert BadOwner();
        uint256 current = currentPet[hlAccount];
        if (current != 0) {
            uint64 diedAt = _pets[current].diedAt;
            if (diedAt == 0) revert PetAlive();
            if (block.timestamp < diedAt + COOLDOWN) revert Cooldown();
        }
        bytes32 digest = _hashTypedDataV4(
            keccak256(abi.encode(HATCH_TYPEHASH, hlAccount, owner_, agent, hatchNonce[hlAccount]++, deadline))
        );
        if (!SignatureChecker.isValidSignatureNow(hlAccount, digest, signature)) revert BadSignature();

        petId = ++petCount;
        Pet storage p = _pets[petId];
        p.hlAccount = hlAccount;
        p.owner = owner_;
        p.bornAt = uint64(block.timestamp);
        p.agent = agent;
        previous[petId] = current;
        currentPet[hlAccount] = petId;
        emit Hatched(petId, hlAccount, owner_, agent);
    }

    /// @notice Voids every hatch signature the caller has handed out and not yet used.
    function cancelHatch() external {
        emit HatchCancelled(msg.sender, hatchNonce[msg.sender]++);
    }

    function epochEnd(uint256 epoch) public view returns (uint256) {
        return genesis + (epoch + 1) * EPOCH;
    }

    /// @notice Posts an epoch's roots. A disputed epoch may be posted again, with signatures over the new revision;
    /// any other repeat is refused. Its claims open once the challenge window in force at posting has passed.
    function applySnapshot(
        uint256 epoch,
        bytes32 pointsRoot,
        bytes32 stateRoot,
        uint256 totalPoints,
        bytes[] calldata signatures
    ) external {
        if (block.timestamp < epochEnd(epoch)) revert EpochOpen();
        Snapshot storage s = _snapshots[epoch];
        if (s.appliedAt != 0 && !s.disputed) revert SnapshotExists();
        if (totalPoints == 0 && pointsRoot != bytes32(0)) revert BadSnapshot();
        _checkAttested(
            keccak256(abi.encode(SNAPSHOT_TYPEHASH, epoch, revision[epoch], pointsRoot, stateRoot, totalPoints)),
            signatures
        );
        _snapshots[epoch] = Snapshot(
            pointsRoot,
            stateRoot,
            totalPoints,
            uint64(block.timestamp),
            uint64(block.timestamp + challengeWindow),
            false
        );
        emit SnapshotApplied(epoch, pointsRoot, stateRoot, totalPoints);
    }

    /// @notice Freezes one epoch's claims inside its challenge window until attesters post a corrected root.
    function dispute(uint256 epoch) external onlyGuardian {
        Snapshot storage s = _snapshots[epoch];
        if (s.appliedAt == 0 || s.disputed || block.timestamp >= s.finalAt) revert NotDisputable();
        s.disputed = true;
        revision[epoch] += 1;
        emit SnapshotDisputed(epoch);
    }

    function finalized(uint256 epoch) public view returns (bool) {
        Snapshot storage s = _snapshots[epoch];
        return s.appliedAt != 0 && !s.disputed && block.timestamp >= s.finalAt;
    }

    /// @notice Writes a pet's state from a finalized epoch on chain. Permissionless: the proof is the authority.
    function syncPet(
        uint256 epoch,
        uint256 petId,
        uint32 streakDays,
        uint16 level,
        uint16 peakLevel,
        uint16 healthBps,
        uint16 moodBps,
        bytes32[] calldata proof
    ) external {
        if (!finalized(epoch)) revert NotFinal();
        Pet storage p = _pets[petId];
        if (p.bornAt == 0) revert NoPet();
        // A recorded death is final: its attested streak and peak level must not be overwritten by an older day.
        if (p.diedAt != 0) revert PetDead();
        if (epoch < p.syncedEpoch) revert Stale();
        bytes32 leaf = keccak256(
            bytes.concat(keccak256(abi.encode(epoch, petId, streakDays, level, peakLevel, healthBps, moodBps)))
        );
        if (!MerkleProof.verifyCalldata(proof, _snapshots[epoch].stateRoot, leaf)) revert BadProof();
        p.streakDays = streakDays;
        p.level = level;
        p.peakLevel = peakLevel;
        p.healthBps = healthBps;
        p.moodBps = moodBps;
        p.syncedEpoch = uint32(epoch + 1);
        emit PetSynced(petId, epoch, streakDays, level, peakLevel, healthBps, moodBps);
    }

    /// @notice Records a liquidation and raises the pet's relic. Never paused: a death cannot be held back.
    function kill(Death calldata d, bytes[] calldata signatures) external {
        Pet storage p = _pets[d.petId];
        if (p.bornAt == 0) revert NoPet();
        if (p.diedAt != 0) revert PetDead();
        if (d.diedAt < p.bornAt || d.diedAt > block.timestamp) revert BadDeath();
        _checkAttested(
            keccak256(
                abi.encode(
                    DEATH_TYPEHASH,
                    d.petId,
                    d.diedAt,
                    d.leverageX10,
                    d.long,
                    d.backstop,
                    d.coin,
                    d.fillHash,
                    d.streakDays,
                    d.peakLevel
                )
            ),
            signatures
        );
        p.diedAt = d.diedAt;
        p.streakDays = d.streakDays;
        p.peakLevel = d.peakLevel;
        deaths[p.hlAccount] += 1;
        gravestone.mint(
            p.owner,
            IGravestone.Relic({
                petId: d.petId,
                hlAccount: p.hlAccount,
                bornAt: p.bornAt,
                diedAt: d.diedAt,
                streakDays: d.streakDays,
                peakLevel: d.peakLevel,
                leverageX10: d.leverageX10,
                long: d.long,
                backstop: d.backstop,
                agent: p.agent,
                coin: d.coin
            })
        );
        emit Died(d.petId, p.hlAccount, d.diedAt, d.coin, d.fillHash);
    }

    function pet(uint256 petId) external view returns (Pet memory) {
        return _pets[petId];
    }

    /// @notice The account's current pet, alive or the last one to die. petId 0 means it never hatched.
    function petOf(address hlAccount) external view returns (uint256 petId, Pet memory) {
        petId = currentPet[hlAccount];
        return (petId, _pets[petId]);
    }

    function snapshot(uint256 epoch) external view returns (Snapshot memory) {
        return _snapshots[epoch];
    }

    function signers() external view returns (address[] memory) {
        return _signers;
    }

    function domainSeparator() external view returns (bytes32) {
        return _domainSeparatorV4();
    }

    function setSigners(address[] calldata signers_, uint256 threshold_) external onlyOwner {
        _setSigners(signers_, threshold_);
    }

    function setGuardian(address guardian_) external onlyOwner {
        guardian = guardian_;
        emit GuardianSet(guardian_);
    }

    /// @notice Applies to snapshots posted from now on; a posted snapshot keeps the window it was posted under.
    function setChallengeWindow(uint256 window) external onlyOwner {
        _setChallengeWindow(window);
    }

    function _setChallengeWindow(uint256 window) internal {
        if (window < MIN_CHALLENGE_WINDOW || window > MAX_CHALLENGE_WINDOW) revert BadWindow();
        challengeWindow = window;
        emit ChallengeWindowSet(window);
    }

    function pause() external onlyGuardian {
        _pause();
    }

    function unpause() external onlyGuardian {
        _unpause();
    }

    function _setSigners(address[] calldata signers_, uint256 threshold_) internal {
        if (threshold_ == 0 || threshold_ > signers_.length) revert BadSigners();
        for (uint256 i; i < _signers.length; ++i) {
            isSigner[_signers[i]] = false;
        }
        for (uint256 i; i < signers_.length; ++i) {
            if (signers_[i] == address(0) || isSigner[signers_[i]]) revert BadSigners();
            isSigner[signers_[i]] = true;
        }
        _signers = signers_;
        threshold = threshold_;
        emit SignersSet(signers_, threshold_);
    }

    /// @dev Signatures must come from distinct signers in strictly ascending address order.
    function _checkAttested(bytes32 structHash, bytes[] calldata signatures) internal view {
        if (signatures.length < threshold) revert BadSignature();
        bytes32 digest = _hashTypedDataV4(structHash);
        address last;
        for (uint256 i; i < signatures.length; ++i) {
            address signer = ECDSA.recover(digest, signatures[i]);
            if (signer <= last || !isSigner[signer]) revert BadSignature();
            last = signer;
        }
    }

    function _authorizeUpgrade(address) internal override onlyOwner {}
}
