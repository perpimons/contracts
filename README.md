# Perpimons contracts

[![CI](https://github.com/perpimons/contracts/actions/workflows/ci.yml/badge.svg)](https://github.com/perpimons/contracts/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Solidity contracts for Perpimons on Elysium, Kinetiq's layer 2 for Hyperliquid: pets, daily results, rewards, relics and
cosmetics. Perpimons turns a Hyperliquid account into a pet whose health follows the account's margin; it grows while
the account survives with real exposure and goes down when the account is liquidated.

> **Status: pre-launch.** The contracts are not deployed to any public network and have not had an external audit.
> Addresses will be listed here once they are, together with their verified source.

## Contracts

| Contract | Purpose | Upgradeable |
|---|---|---|
| [`PetRegistry`](src/PetRegistry.sol) | One live pet per Hyperliquid account; an account can hatch again a day after its pet goes down. Records hatches, daily result roots, deaths and synced pet state. | Yes, through the timelock |
| [`SurvivalMiner`](src/SurvivalMiner.sol) | Pays each day's rewards pro rata to points against the registry's final root. Claims stay open for 30 days. | Yes, through the timelock |
| [`RewardVault`](src/RewardVault.sol) | Holds each day's funded budget. Budgets freeze when the day starts and only the miner can release them. | No |
| [`RewardReserve`](src/RewardReserve.sol) | Holds unallocated rewards. Can only fund the next day at the vault, at most 500,000 tokens per day. | No |
| [`Gravestone`](src/Gravestone.sol) | A soulbound ERC-721 relic (ERC-5192) for every pet that went down. | No; the art renderer can be replaced |
| [`RelicRenderer`](src/RelicRenderer.sol) | Draws each relic as an on-chain SVG. | Replaceable by the timelock |
| [`Lineage`](src/Lineage.sol) | Records an inheritance: after a death, the owner sends tokens to an unrecoverable address (`0x…dEaD`) to pass part of the fallen pet's looks and level to its replacement. The attesters apply the effect in the pet's signed state. | No |
| [`Wardrobe`](src/Wardrobe.sol) | Cosmetic skins for living pets. Skins never affect rewards. | No; listings through the timelock |

[`Deploy.s.sol`](script/Deploy.s.sol) deploys the whole set in one pass and hands every configurable or upgradeable
contract to an OpenZeppelin `TimelockController` with a delay of at least 48 hours. The game token is a standard
18-decimal ERC-20 issued separately; these contracts take its address and never mint it.

## How rewards move

```mermaid
flowchart LR
    reserve[RewardReserve] -- "allocator funds the next day<br/>(at most 500,000 per day)" --> vault[RewardVault]
    funders[Anyone] -- "fund a future day" --> vault
    vault -- "released on the first claim<br/>after the root is final" --> miner[SurvivalMiner]
    registry[PetRegistry] -. "final points root" .-> miner
    miner -- "claims within 30 days" --> players[Pet owners]
    miner -- "unpaid remainder, dust and empty days" --> reserve
```

1. Each day is one UTC calendar day; the contracts call it an epoch, and epoch 0 starts at the deployment's genesis.
   A day's budget is whatever was funded before it started; an unfunded day pays nothing but still counts toward
   streaks.
2. After the day closes, the attesters (the keys that sign each day's results) post a points root, the Merkle root of
   every pet's points, to the registry. The guardian can dispute it during the challenge window. Once that window
   passes, the root is final.
3. Each pet's owner claims its share: the day's budget times the pet's points over the day's total points.
4. Claims stay open for 30 days after the root is final, plus any time spent paused. After that, anyone can call
   `recycle(day)` to return the unpaid remainder to the reserve. A day with no points, or one where every point was
   claimed, can be recycled as soon as its root is final.

## Roles and their powers

Every power below is visible on-chain. Read this table before relying on the contracts.

| Role | Can | Cannot |
|---|---|---|
| Timelock (48 h delay at deployment) | Upgrade the registry and miner, replace the relic renderer, change the attester set, challenge window and guardians, list and retire skins, and change its own delay | Act without waiting out its current delay |
| Attesters (threshold signatures) | Post each day's points and state roots, and confirmed deaths | Post a root for a day that has not closed, or replace a final root |
| Guardian | Pause hatches, claims and recycling; dispute a root inside its challenge window, which holds that day's claims until a root it accepts is posted | Change roots, balances or upgrades, or shorten a claim window: paused time is added to every claim deadline |
| Reserve allocator (2-of-3 multisig) | Fund the next unstarted day from the reserve, up to the daily cap | Withdraw from the reserve, fund past days or exceed the cap |
| Anyone | Fund a future day, claim on behalf of an owner (tokens always go to the owner), recycle an eligible day | Change any budget once its day has started |

The deployment's `ADMIN` address is the timelock's only proposer and executor, so it controls every upgrade. The
deployment script does not check what kind of account it is; use a multisig. The 48-hour delay is checked at
deployment; the timelock can change it later, but only through an operation that itself waits out the current delay.

The reserve has no withdrawal function and its only destination is the vault. That limits what can happen to
unallocated rewards; it does not remove trust in the attesters or in upgrades made through the timelock. A
compromised attester quorum could post wrong results, and a harmful miner upgrade could take every day's budget once
that day closes. Once live, each day's results will be published with their inputs, so anyone can recompute the posted
roots with the rules in [perpimons/sdk](https://github.com/perpimons/sdk) and check builder fees against Hyperliquid's
public files.

## Build and test

Requirements: [Foundry](https://getfoundry.sh) 1.8 or later and [Bun](https://bun.sh) 1.3 or later (npm also works).

```sh
git clone https://github.com/perpimons/contracts.git
cd contracts
bun install          # OpenZeppelin dependencies
forge build
forge test
```

The suite includes unit tests for every contract, fuzz tests and invariant tests over random hatches, deaths, days,
claims and recycling. [forge-std](https://github.com/foundry-rs/forge-std) v1.17.0 is vendored under `lib/`.

## Deploy locally

[`DeployLocal.s.sol`](script/DeployLocal.s.sol) deploys the full set on a local Anvil chain with a stand-in token and
allocator ([`script/fixtures`](script/fixtures)), deposits 100,000,000 tokens into the reserve and funds the first two
days directly at the vault, which anyone may do for a future day; the 500,000 cap applies only to the reserve. It
refuses to run against anything but Anvil.

```sh
anvil
```

In a second terminal, using Anvil's first development account:

```sh
export DEPLOYER_KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
export ADMIN=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266 GUARDIAN=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
export TREASURY=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
export SIGNERS=0x70997970C51812dc3A010C7d01b50e0d17dc79C8,0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC
export GENESIS=$(( ($(date +%s) / 86400 + 1) * 86400 ))   # next 00:00 UTC
forge script script/DeployLocal.s.sol:DeployLocal --rpc-url http://127.0.0.1:8545 --broadcast
```

The addresses are written to `deployments/31337.json`, and Forge keeps its transaction records under `broadcast/` and
`cache/`. Without `--broadcast`, the script only simulates and writes no deployment file. The stand-in allocator is a
2-of-3 of the deployer and Anvil's development accounts 1 and 2, so allocations from the reserve can be approved
locally with their published keys:

```sh
RESERVE=$(jq -r .reserve deployments/31337.json) VAULT=$(jq -r .vault deployments/31337.json)
ALLOCATOR=$(jq -r .allocator deployments/31337.json)
cast call $RESERVE "available()(uint256)"            # 100,000,000 tokens, in wei
cast call $RESERVE "nextEpoch()(uint256)"            # 0 until genesis: the next day that can be funded
NONCE=$(cast call $ALLOCATOR "nonce()(uint256)")
for KEY in 0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d \
           0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a; do
  cast send $ALLOCATOR "approveAllocation(address,uint256,uint256,uint256)" $RESERVE 0 500000000000000000000000 $NONCE --private-key $KEY
done
cast call $VAULT "emissionFor(uint256)(uint256)" 0   # day 0's budget, now 500,000 tokens higher
```

Optional settings, with their defaults:

| Variable | Default | Meaning |
|---|---|---|
| `THRESHOLD` | `2` | Attester signatures required for roots and deaths |
| `CHALLENGE_WINDOW` | `86400` | Seconds a posted root can be disputed (12 hours to 7 days) |
| `TIMELOCK_DELAY` | `172800` | Timelock delay in seconds (at least 48 hours) |
| `LINEAGE_COST_PER_BPS` | `100e18` | Tokens sent to the unrecoverable address per basis point of inheritance |
| `LINEAGE_WINDOW` | `604800` | Seconds after the new pet hatches during which an inheritance can be recorded |
| `DEPLOYMENT_NAME` | chain ID | File name under `deployments/` |

For a real deployment, `Deploy.s.sol` reads the same variables plus `GAME_TOKEN` (the game token, an 18-decimal
ERC-20) and `RESERVE_ALLOCATOR` (a 2-of-3 multisig), and checks both before creating anything.

## Security

Report vulnerabilities privately, as described in [SECURITY.md](SECURITY.md). Do not open a public issue for a
security problem.

## License

[MIT](LICENSE)

Perpimons is not affiliated with or endorsed by Hyperliquid or Kinetiq.
