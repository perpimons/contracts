// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

interface IPetRegistry {
    struct Pet {
        address hlAccount;
        address owner;
        uint64 bornAt;
        /// 0 while the pet is alive.
        uint64 diedAt;
        /// Days on the road: eligible epochs lived, as of `syncedEpoch` or of death once killed. An ineligible epoch
        /// pauses the count.
        uint32 streakDays;
        /// Last epoch whose state was synced, plus one. 0 means never synced.
        uint32 syncedEpoch;
        uint16 level;
        uint16 peakLevel;
        uint16 healthBps;
        uint16 moodBps;
        /// Hatched by a trading bot or AI agent for its own account. Fixed at hatch.
        bool agent;
    }

    struct Snapshot {
        bytes32 pointsRoot;
        bytes32 stateRoot;
        uint256 totalPoints;
        uint64 appliedAt;
        /// Claims open and disputes close at this time, fixed when the snapshot is posted.
        uint64 finalAt;
        bool disputed;
    }

    function pet(uint256 petId) external view returns (Pet memory);
    function petOf(address hlAccount) external view returns (uint256 petId, Pet memory);
    function snapshot(uint256 epoch) external view returns (Snapshot memory);
    function finalized(uint256 epoch) external view returns (bool);
    function epochEnd(uint256 epoch) external view returns (uint256);
    function previous(uint256 petId) external view returns (uint256);
}

interface IGravestone {
    struct Relic {
        uint256 petId;
        address hlAccount;
        uint64 bornAt;
        uint64 diedAt;
        uint32 streakDays;
        uint16 peakLevel;
        uint16 leverageX10;
        bool long;
        bool backstop;
        bool agent;
        bytes32 coin;
    }

    function mint(address to, Relic calldata relic) external;
}

interface IRelicRenderer {
    function tokenURI(IGravestone.Relic calldata relic) external view returns (string memory);
}
