// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Deploy, Deployment} from "./Deploy.s.sol";
import {LocalToken} from "./fixtures/LocalToken.sol";
import {LocalAllocator} from "./fixtures/LocalAllocator.sol";

/// Deploys the full set on a local Anvil chain with a stand-in token and allocator, and funds it for testing. It
/// refuses to run anywhere but Anvil; production deployments use Deploy with the game token's address as GAME_TOKEN.
contract DeployLocal is Deploy {
    function run() public override returns (Deployment memory d) {
        require(vm.rpc("anvil_nodeInfo", "[]").length > 0, "fixture deployment requires Anvil");
        uint256 key = vm.envUint("DEPLOYER_KEY");
        address creator = vm.addr(key);
        address[] memory recipients = new address[](1);
        recipients[0] = creator;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 1_000_000_000e18;
        address[] memory owners = new address[](3);
        owners[0] = creator;
        // Anvil's development accounts 1 and 2, whose keys are public, so allocations can be approved locally.
        owners[1] = 0x70997970C51812dc3A010C7d01b50e0d17dc79C8;
        owners[2] = 0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC;
        vm.startBroadcast(key);
        LocalToken fixture = new LocalToken(recipients, amounts);
        LocalAllocator allocator = new LocalAllocator(owners);
        vm.stopBroadcast();
        vm.setEnv("GAME_TOKEN", vm.toString(address(fixture)));
        vm.setEnv("RESERVE_ALLOCATOR", vm.toString(address(allocator)));
        d = super.run();
        require(block.timestamp < d.vault.genesis(), "fixture funding needs a future genesis");
        vm.startBroadcast(key);
        fixture.approve(address(d.vault), 7_980_000e18);
        d.vault.fund(0, 4_000_000e18);
        d.vault.fund(1, 3_980_000e18);
        fixture.approve(address(d.reserve), 100_000_000e18);
        d.reserve.deposit(100_000_000e18);
        vm.stopBroadcast();
    }
}
