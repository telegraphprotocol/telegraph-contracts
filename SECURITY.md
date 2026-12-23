# Security Policy

**Report vulnerabilities in these contracts privately, through GitHub. Do not use email or public Issues.**

## How to report

Open a private report here:
**https://github.com/telegraphprotocol/telegraph-contracts/security/advisories/new**
(or **Security** tab → **Report a vulnerability**; you need to be signed in to GitHub).

Only you and the Telegraph maintainers can see your report. Other participants cannot see or copy it.
GitHub records the submission time, which we use for first-to-report.

Include:

1. the contract and function (file and line at the commit below);
2. the impact: what an attacker gains or what breaks, and who loses what;
3. a reproduction: a Foundry test (`forge test --match-test <name>`) against this repository is best;
4. your Anjoman handle and a payout address, if the report is for the hackathon challenge.

We reply in the report thread while we verify and fix it.

How to audit the contracts, with tools and commands: [AUDIT_GUIDE.md](AUDIT_GUIDE.md).

## Scope

| In scope | |
|---|---|
| Source | `contracts/evm/**` at release tag `season2-part2` (contracts at commit `908b030`; Telegraph monorepo `exp/stage-node-fixes` `d1291c2c`) |
| Deployment | the Ethereum Sepolia diamond `0x72a70e949362670Bf8bceAd24eFC5b8f950aa08b` and the facets listed in `deployments/sepolia.json` |

Out of scope: `contracts/script` and `contracts/tests` (tooling), `contracts/lib` (forge-std, OpenZeppelin),
code under `contracts/evm` that the deployment does not use (`evm/test/`, `evm/examples/`, `Port.sol`,
`PortToken.sol`, `Proxy.sol`, `ProxyDataBuilder.sol`, and facets not listed in `deployments/sepolia.json`),
the off-chain node, websites and third-party services, issues that need the owner or another privileged
key to act against the protocol, gas-only optimisations, and anything already listed in
`docs/ops/contracts.md` as a known limit.

## Good-faith testing

Test on a local fork (`anvil --fork-url <Sepolia RPC>`), not against the live testnet diamond. Do not
disrupt the testnet for others, do not access data that is not yours, and stop once the issue is shown.

## Rewards

The Telegraph hackathon (Season II, Part 2) runs a Smart Contract Security challenge for independently
verified vulnerabilities in this scope. Its terms are on the hackathon page at
[anjoman.ai](https://anjoman.ai). Outside that challenge, this is a disclosure policy, not a standing bounty.
