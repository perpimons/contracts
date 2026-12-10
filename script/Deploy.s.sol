// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Script, console} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {RewardVault} from "../src/RewardVault.sol";
import {RewardReserve} from "../src/RewardReserve.sol";
import {IRewardReserve} from "../src/interfaces/IRewardReserve.sol";
import {IRewardVault} from "../src/interfaces/IRewardVault.sol";
import {IAllocator} from "../src/interfaces/IAllocator.sol";
import {PetRegistry} from "../src/PetRegistry.sol";
import {SurvivalMiner} from "../src/SurvivalMiner.sol";
import {Gravestone} from "../src/Gravestone.sol";
import {RelicRenderer} from "../src/RelicRenderer.sol";
import {Lineage} from "../src/Lineage.sol";
import {Wardrobe} from "../src/Wardrobe.sol";
import {IGravestone, IPetRegistry} from "../src/interfaces/IPetRegistry.sol";

struct Config {
    IERC20 token;
    uint256 genesis;
    uint256 challengeWindow;
    uint256 timelockDelay;
    address admin;
    address guardian;
    address treasury;
    address allocator;
    address[] signers;
    uint256 threshold;
    uint256 lineageCostPerBps;
    uint256 lineageWindow;
}

struct Deployment {
    TimelockController timelock;
    IERC20 token;
    RewardVault vault;
    RewardReserve reserve;
    PetRegistry registry;
    SurvivalMiner miner;
    Gravestone gravestone;
    RelicRenderer renderer;
    Lineage lineage;
    Wardrobe wardrobe;
}

/// Deploys the whole set in one pass. Addresses that depend on each other are predicted from the creator's nonce, so
/// nothing needs a second initialization call. The timelock owns everything upgradeable or configurable.
contract Deploy is Script {
    function deploy(Config memory c, address creator) public returns (Deployment memory d) {
        require(c.admin != address(0) && c.guardian != address(0) && c.treasury != address(0), "roles must be set");
        require(c.genesis > block.timestamp, "genesis must be in the future");
        require(c.timelockDelay >= 2 days, "timelock delay under 48 h");
        require(c.challengeWindow >= 12 hours && c.challengeWindow <= 7 days, "challenge window out of range");
        require(c.lineageCostPerBps > 0 && c.lineageWindow > 0, "lineage price and window must be set");
        require(c.genesis % 1 days == 0, "genesis must be 00:00 UTC");
        require(c.threshold > 1, "threshold must be at least 2");
        require(address(c.token).code.length > 0, "token must be deployed");
        require(IERC20Metadata(address(c.token)).decimals() == 18, "token must use 18 decimals");
        require(c.allocator.code.length > 0, "allocator must be deployed");
        require(IAllocator(c.allocator).getThreshold() == 2, "allocator threshold must be 2");
        address[] memory owners = IAllocator(c.allocator).getOwners();
        require(owners.length == 3, "allocator must have 3 owners");
        for (uint256 i; i < owners.length; ++i) {
            require(owners[i] != address(0), "allocator owner must be set");
            for (uint256 j; j < i; ++j) {
                require(owners[i] != owners[j], "allocator owners must be distinct");
            }
        }
        uint64 n = vm.getNonce(creator);
        address vaultAt = vm.computeCreateAddress(creator, n + 4);
        address gravestoneAt = vm.computeCreateAddress(creator, n + 5);
        address registryAt = vm.computeCreateAddress(creator, n + 6);
        address minerAt = vm.computeCreateAddress(creator, n + 7);
        address reserveAt = vm.computeCreateAddress(creator, n + 10);

        address[] memory admins = new address[](1);
        admins[0] = c.admin;
        d.timelock = new TimelockController(c.timelockDelay, admins, admins, address(0));
        d.renderer = new RelicRenderer();
        PetRegistry registryImpl = new PetRegistry();
        SurvivalMiner minerImpl = new SurvivalMiner();

        d.token = c.token;
        d.vault = new RewardVault(d.token, minerAt, c.genesis);
        d.gravestone = new Gravestone(registryAt, d.renderer, address(d.timelock));
        d.registry = PetRegistry(
            address(
                new ERC1967Proxy(
                    address(registryImpl),
                    abi.encodeCall(
                        PetRegistry.initialize,
                        (
                            address(d.timelock),
                            c.guardian,
                            IGravestone(gravestoneAt),
                            c.genesis,
                            c.challengeWindow,
                            c.signers,
                            c.threshold
                        )
                    )
                )
            )
        );
        d.miner = SurvivalMiner(
            address(
                new ERC1967Proxy(
                    address(minerImpl),
                    abi.encodeCall(
                        SurvivalMiner.initialize,
                        (
                            address(d.timelock),
                            c.guardian,
                            IPetRegistry(registryAt),
                            IRewardVault(address(d.vault)),
                            IRewardReserve(reserveAt)
                        )
                    )
                )
            )
        );
        d.lineage = new Lineage(IPetRegistry(address(d.registry)), d.token, c.lineageCostPerBps, c.lineageWindow);
        d.wardrobe = new Wardrobe(IPetRegistry(address(d.registry)), d.token, c.treasury, address(d.timelock));
        d.reserve = new RewardReserve(d.token, d.vault, c.genesis, c.allocator);

        require(address(d.vault) == vaultAt, "vault address");
        require(address(d.gravestone) == gravestoneAt, "gravestone address");
        require(address(d.registry) == registryAt, "registry address");
        require(address(d.miner) == minerAt, "miner address");
        require(address(d.reserve) == reserveAt, "reserve address");
    }

    function configFromEnv() public view returns (Config memory c) {
        c.token = IERC20(vm.envAddress("GAME_TOKEN"));
        c.genesis = vm.envUint("GENESIS");
        c.challengeWindow = vm.envOr("CHALLENGE_WINDOW", uint256(1 days));
        c.timelockDelay = vm.envOr("TIMELOCK_DELAY", uint256(2 days));
        c.admin = vm.envAddress("ADMIN");
        c.guardian = vm.envAddress("GUARDIAN");
        c.treasury = vm.envAddress("TREASURY");
        c.allocator = vm.envAddress("RESERVE_ALLOCATOR");
        c.signers = vm.envAddress("SIGNERS", ",");
        c.threshold = vm.envOr("THRESHOLD", uint256(2));
        c.lineageCostPerBps = vm.envOr("LINEAGE_COST_PER_BPS", uint256(100e18));
        c.lineageWindow = vm.envOr("LINEAGE_WINDOW", uint256(7 days));
    }

    function run() public virtual returns (Deployment memory d) {
        Config memory c = configFromEnv();
        uint256 key = vm.envUint("DEPLOYER_KEY");
        address creator = vm.addr(key);
        vm.startBroadcast(key);
        d = deploy(c, creator);
        vm.stopBroadcast();

        // A simulation predicts addresses that never receive code; only a broadcast may record them as a deployment.
        if (!vm.isContext(VmSafe.ForgeContext.ScriptBroadcast) && !vm.isContext(VmSafe.ForgeContext.ScriptResume)) {
            console.log("simulation only: no deployment file written");
            return d;
        }

        string memory o = "deployment";
        vm.serializeUint(o, "chainId", block.chainid);
        vm.serializeUint(o, "genesis", c.genesis);
        vm.serializeAddress(o, "timelock", address(d.timelock));
        vm.serializeAddress(o, "token", address(d.token));
        vm.serializeAddress(o, "vault", address(d.vault));
        vm.serializeAddress(o, "reserve", address(d.reserve));
        vm.serializeAddress(o, "allocator", c.allocator);
        vm.serializeAddress(o, "registry", address(d.registry));
        vm.serializeAddress(o, "miner", address(d.miner));
        vm.serializeAddress(o, "gravestone", address(d.gravestone));
        vm.serializeAddress(o, "renderer", address(d.renderer));
        vm.serializeAddress(o, "lineage", address(d.lineage));
        string memory json = vm.serializeAddress(o, "wardrobe", address(d.wardrobe));
        string memory name = vm.envOr("DEPLOYMENT_NAME", vm.toString(block.chainid));
        vm.createDir("./deployments", true);
        vm.writeJson(json, string.concat("./deployments/", name, ".json"));
        console.log("registry", address(d.registry));
        console.log("miner", address(d.miner));
    }
}
