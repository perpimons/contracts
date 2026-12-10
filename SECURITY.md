# Security policy

These contracts will hold and pay out player rewards.

## Reporting a vulnerability

Report privately through [GitHub's private vulnerability reporting](https://github.com/perpimons/contracts/security/advisories/new)
or by email to security@perpimons.com. Please do not open a public issue, pull request or discussion about it.

Include the affected contract and function, the commit you tested, the impact you expect and the steps or a test that
reproduces it. A failing Foundry test is the fastest way for us to confirm a finding.

We aim to acknowledge a report within three business days and to share our assessment within ten. We will keep you
informed while we work on a fix, coordinate the disclosure date with you and credit you in the advisory unless you
prefer otherwise.

## Scope

In scope: everything under `src/` and the deployment scripts under `script/`, at the latest commit on `main`.

We are especially interested in issues that could:

- release, claim or recycle more than a day's funded budget, or pay the wrong owner;
- move tokens out of `RewardReserve` other than through a capped allocation to the vault;
- accept a hatch, root or death without the required signatures, or replay one;
- bypass the timelock, the challenge window or a pause.

Out of scope: the token contract itself, Hyperliquid, Elysium and other third-party systems; issues that
require a compromised timelock proposer, attester quorum or allocator signers; gas optimizations and style. Concerns
about how those roles are set up or operated are still welcome at security@perpimons.com.

## Safe harbor

We will not pursue legal action against research done in good faith that follows this policy, avoids harm to players
and their data, and gives us reasonable time to fix an issue before disclosure. Test against a local or forked chain,
never against live user funds.

There is no paid bug bounty program at this time.
