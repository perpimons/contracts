// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Deploy, Config, Deployment} from "../script/Deploy.s.sol";
import {PetRegistry} from "../src/PetRegistry.sol";
import {SurvivalMiner} from "../src/SurvivalMiner.sol";
import {TestToken} from "./TestToken.sol";
import {LocalAllocator} from "../script/fixtures/LocalAllocator.sol";

abstract contract Base is Test {
    uint256 internal constant GENESIS = 1_798_761_600; // 2027-01-01 00:00 UTC
    uint256 internal constant SUPPLY = 1_000_000_000e18;

    Deployment internal d;
    PetRegistry internal registry;
    SurvivalMiner internal miner;

    address internal admin = makeAddr("admin");
    address internal guardian = makeAddr("guardian");
    address internal treasury = makeAddr("treasury");
    uint256[3] internal signerKeys;
    address[] internal signerAddrs;

    function setUp() public virtual {
        vm.warp(GENESIS - 1 days);
        signerAddrs = new address[](3);
        for (uint256 i; i < 3; ++i) {
            signerKeys[i] = uint256(keccak256(abi.encode("attester", i)));
            signerAddrs[i] = vm.addr(signerKeys[i]);
        }
        Config memory c = Config({
            token: createToken(),
            genesis: GENESIS,
            challengeWindow: 1 days,
            timelockDelay: 2 days,
            admin: admin,
            guardian: guardian,
            treasury: treasury,
            allocator: address(new LocalAllocator(signerAddrs)),
            signers: signerAddrs,
            threshold: 2,
            lineageCostPerBps: 100e18,
            lineageWindow: 7 days
        });
        Deploy s = new Deploy();
        d = s.deploy(c, address(s));
        d.token.approve(address(d.vault), 7_980_000e18);
        d.vault.fund(0, 4_000_000e18);
        d.vault.fund(1, 3_980_000e18);
        d.token.transfer(treasury, SUPPLY - 7_980_000e18);
        registry = d.registry;
        miner = d.miner;
        vm.warp(GENESIS);
    }

    function createToken() internal virtual returns (TestToken) {
        return new TestToken(SUPPLY);
    }

    function digest(bytes32 structHash) internal view returns (bytes32) {
        return keccak256(abi.encodePacked("\x19\x01", registry.domainSeparator(), structHash));
    }

    function hatchSig(uint256 key, address owner, bool agent, uint256 deadline) internal view returns (bytes memory) {
        address hl = vm.addr(key);
        bytes32 h =
            keccak256(abi.encode(registry.HATCH_TYPEHASH(), hl, owner, agent, registry.hatchNonce(hl), deadline));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest(h));
        return abi.encodePacked(r, s, v);
    }

    function hatch(uint256 key) internal returns (uint256) {
        address hl = vm.addr(key);
        return
            registry.hatch(
                hl, hl, false, block.timestamp + 1 hours, hatchSig(key, hl, false, block.timestamp + 1 hours)
            );
    }

    /// Signatures from the given signer indexes, sorted by address as the registry requires.
    function attest(bytes32 structHash, uint256[] memory which) internal view returns (bytes[] memory sigs) {
        bytes32 dg = digest(structHash);
        uint256 n = which.length;
        address[] memory addrs = new address[](n);
        uint256[] memory keys = new uint256[](n);
        for (uint256 i; i < n; ++i) {
            keys[i] = signerKeys[which[i]];
            addrs[i] = vm.addr(keys[i]);
        }
        for (uint256 i = 1; i < n; ++i) {
            for (uint256 j = i; j > 0 && addrs[j - 1] > addrs[j]; --j) {
                (addrs[j - 1], addrs[j]) = (addrs[j], addrs[j - 1]);
                (keys[j - 1], keys[j]) = (keys[j], keys[j - 1]);
            }
        }
        sigs = new bytes[](n);
        for (uint256 i; i < n; ++i) {
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(keys[i], dg);
            sigs[i] = abi.encodePacked(r, s, v);
        }
    }

    function two() internal pure returns (uint256[] memory w) {
        w = new uint256[](2);
        w[0] = 0;
        w[1] = 2;
    }

    function snapshotHash(uint256 epoch, bytes32 pr, bytes32 sr, uint256 total) internal view returns (bytes32) {
        return keccak256(abi.encode(registry.SNAPSHOT_TYPEHASH(), epoch, registry.revision(epoch), pr, sr, total));
    }

    function applySnapshot(uint256 epoch, bytes32 pr, bytes32 sr, uint256 total) internal {
        registry.applySnapshot(epoch, pr, sr, total, attest(snapshotHash(epoch, pr, sr, total), two()));
    }

    function deathHash(PetRegistry.Death memory x) internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                registry.DEATH_TYPEHASH(),
                x.petId,
                x.diedAt,
                x.leverageX10,
                x.long,
                x.backstop,
                x.coin,
                x.fillHash,
                x.streakDays,
                x.peakLevel
            )
        );
    }

    function kill(uint256 petId, uint64 diedAt) internal {
        PetRegistry.Death memory x =
            PetRegistry.Death(petId, diedAt, 250, true, false, bytes32("ETH"), keccak256("fill"), 3, 2);
        registry.kill(x, attest(deathHash(x), two()));
    }

    function pointsLeaf(uint256 epoch, uint256 petId, address owner, uint256 points) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(epoch, petId, owner, points))));
    }

    function hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }

    /// Root and per-leaf proofs for the same sorted, commutative tree as MerkleTree in the SDK's core package.
    function tree(bytes32[] memory leaves) internal pure returns (bytes32 root, bytes32[][] memory proofs) {
        uint256 n = leaves.length;
        bytes32[] memory layer = new bytes32[](n);
        for (uint256 i; i < n; ++i) {
            layer[i] = leaves[i];
        }
        for (uint256 i = 1; i < n; ++i) {
            for (uint256 j = i; j > 0 && layer[j - 1] > layer[j]; --j) {
                (layer[j - 1], layer[j]) = (layer[j], layer[j - 1]);
            }
        }
        uint256[] memory pos = new uint256[](n);
        for (uint256 i; i < n; ++i) {
            for (uint256 j; j < n; ++j) {
                if (layer[j] == leaves[i]) pos[i] = j;
            }
        }
        proofs = new bytes32[][](n);
        uint256[] memory lens = new uint256[](n);
        for (uint256 i; i < n; ++i) {
            proofs[i] = new bytes32[](32);
        }
        while (layer.length > 1) {
            for (uint256 i; i < n; ++i) {
                uint256 sib = pos[i] ^ 1;
                if (sib < layer.length) proofs[i][lens[i]++] = layer[sib];
                pos[i] >>= 1;
            }
            bytes32[] memory next = new bytes32[]((layer.length + 1) / 2);
            for (uint256 i; i < layer.length; i += 2) {
                next[i / 2] = i + 1 < layer.length ? hashPair(layer[i], layer[i + 1]) : layer[i];
            }
            layer = next;
        }
        for (uint256 i; i < n; ++i) {
            bytes32[] memory p = proofs[i];
            uint256 l = lens[i];
            assembly {
                mstore(p, l)
            }
        }
        root = layer[0];
    }

    function toEpochEnd(uint256 epoch) internal {
        vm.warp(registry.epochEnd(epoch));
    }
}
