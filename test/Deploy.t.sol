// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Deploy, Config, Deployment} from "../script/Deploy.s.sol";
import {TestToken} from "./TestToken.sol";
import {LocalAllocator} from "../script/fixtures/LocalAllocator.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {SurvivalMiner} from "../src/SurvivalMiner.sol";
import {IPetRegistry} from "../src/interfaces/IPetRegistry.sol";
import {IRewardReserve} from "../src/interfaces/IRewardReserve.sol";
import {IRewardVault} from "../src/interfaces/IRewardVault.sol";

contract SixDecimalToken is TestToken {
    constructor() TestToken(1_000e6) {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }
}

contract AllocatorConfig {
    uint256 internal threshold;
    address[] internal owners;

    constructor(uint256 threshold_, address[] memory owners_) {
        threshold = threshold_;
        owners = owners_;
    }

    function getThreshold() external view returns (uint256) {
        return threshold;
    }

    function getOwners() external view returns (address[] memory) {
        return owners;
    }
}

contract DeployTest is Test {
    uint256 internal constant GENESIS = 100 days;
    Config internal config;
    Deploy internal deployer;

    function setUp() public {
        vm.warp(GENESIS - 1 days);
        address[] memory signers = new address[](2);
        signers[0] = makeAddr("signer-one");
        signers[1] = makeAddr("signer-two");
        address[] memory owners = new address[](3);
        owners[0] = makeAddr("allocator-one");
        owners[1] = makeAddr("allocator-two");
        owners[2] = makeAddr("allocator-three");
        config = Config({
            token: new TestToken(1_000e18),
            genesis: GENESIS,
            challengeWindow: 1 days,
            timelockDelay: 2 days,
            admin: makeAddr("admin"),
            guardian: makeAddr("guardian"),
            treasury: makeAddr("treasury"),
            allocator: address(new LocalAllocator(owners)),
            signers: signers,
            threshold: 2,
            lineageCostPerBps: 100e18,
            lineageWindow: 7 days
        });
        deployer = new Deploy();
    }

    function test_rejectsZeroAdminBeforeCreatingContracts() public {
        Config memory c = config;
        c.admin = address(0);
        assertRejected(c);
    }

    function test_rejectsZeroGuardianBeforeCreatingContracts() public {
        Config memory c = config;
        c.guardian = address(0);
        assertRejected(c);
    }

    function test_rejectsZeroTreasuryBeforeCreatingContracts() public {
        Config memory c = config;
        c.treasury = address(0);
        assertRejected(c);
    }

    function test_rejectsGenesisAtCurrentMidnightBeforeCreatingContracts() public {
        vm.warp(GENESIS);
        assertRejected(config);
    }

    function test_rejectsPastMidnightGenesisBeforeCreatingContracts() public {
        vm.warp(GENESIS + 1 days);
        assertRejected(config);
    }

    function test_rejectsNonMidnightGenesisBeforeCreatingContracts() public {
        Config memory c = config;
        c.genesis += 1;
        assertRejected(c);
    }

    function test_rejectsTokenWithoutCodeBeforeCreatingContracts() public {
        Config memory c = config;
        c.token = IERC20(address(0));
        assertRejected(c);
        c.token = IERC20(makeAddr("undeployed-token"));
        assertRejected(c);
    }

    function test_rejectsNon18DecimalTokenBeforeCreatingContracts() public {
        Config memory c = config;
        c.token = new SixDecimalToken();
        assertRejected(c);
    }

    function test_rejectsAllocatorWithoutCodeBeforeCreatingContracts() public {
        Config memory c = config;
        c.allocator = address(0);
        assertRejected(c);
        c.allocator = makeAddr("allocator-eoa");
        assertRejected(c);
    }

    function test_rejectsWrongAllocatorThresholdBeforeCreatingContracts() public {
        Config memory c = config;
        address[] memory owners = LocalAllocator(config.allocator).getOwners();
        c.allocator = address(new AllocatorConfig(1, owners));
        assertRejected(c);
        c.allocator = address(new AllocatorConfig(3, owners));
        assertRejected(c);
    }

    function test_rejectsInvalidAllocatorOwnersBeforeCreatingContracts() public {
        Config memory c = config;
        address[] memory owners = new address[](2);
        owners[0] = makeAddr("first");
        owners[1] = makeAddr("second");
        c.allocator = address(new AllocatorConfig(2, owners));
        assertRejected(c);
        owners = new address[](3);
        owners[0] = makeAddr("first");
        owners[1] = makeAddr("second");
        c.allocator = address(new AllocatorConfig(2, owners));
        assertRejected(c);
        owners[2] = owners[0];
        c.allocator = address(new AllocatorConfig(2, owners));
        assertRejected(c);
    }

    function test_acceptsAnExisting18DecimalTokenWithoutIssuingOrFunding() public {
        Deployment memory d = deployer.deploy(config, address(deployer));
        assertEq(address(d.token), address(config.token));
        assertEq(address(d.vault.token()), address(config.token));
        assertEq(d.vault.beneficiary(), address(d.miner));
        assertEq(d.token.totalSupply(), 1_000e18);
        assertEq(d.token.balanceOf(address(this)), 1_000e18);
        assertEq(d.token.balanceOf(address(d.vault)), 0);
        assertEq(d.vault.totalFunded(), 0);
        assertEq(d.vault.emissionFor(0), 0);
        assertEq(address(d.reserve.token()), address(config.token));
        assertEq(address(d.reserve.vault()), address(d.vault));
        assertEq(d.reserve.genesis(), GENESIS);
        assertEq(d.reserve.allocator(), config.allocator);
        assertEq(d.reserve.available(), 0);
        assertEq(d.reserve.totalAllocated(), 0);
        assertEq(d.reserve.totalDeposited(), 0);
        assertEq(address(d.miner.reserve()), address(d.reserve));
    }

    function test_minerNeedsAReserve() public {
        SurvivalMiner impl = new SurvivalMiner();
        vm.expectRevert(SurvivalMiner.BadConfig.selector);
        new ERC1967Proxy(
            address(impl),
            abi.encodeCall(
                SurvivalMiner.initialize,
                (
                    address(this),
                    address(this),
                    IPetRegistry(address(1)),
                    IRewardVault(address(1)),
                    IRewardReserve(address(0))
                )
            )
        );
    }

    function assertRejected(Config memory c) internal {
        vm.startStateDiffRecording();
        vm.expectRevert();
        deployer.deploy(c, address(deployer));
        VmSafe.AccountAccess[] memory accesses = vm.stopAndReturnStateDiff();
        for (uint256 i; i < accesses.length; ++i) {
            assertTrue(accesses[i].kind != VmSafe.AccountAccessKind.Create, "created before config validation");
        }
    }
}
