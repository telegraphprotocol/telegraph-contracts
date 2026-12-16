# Security Policy

**Report vulnerabilities in these contracts privately. Do not open a public Issue for them.**

## How to report

Use either:

- GitHub: this repository's **Security** tab → **Report a vulnerability** (private to the Telegraph team), or
- email **info@telegraphprotocol.com** with the subject `[SECURITY] Telegraph contracts vulnerability report`.

Include:

1. the contract and function (file and line at the commit below);
2. the impact: what an attacker gains or what breaks, and who loses what;
3. a reproduction: a Foundry test (`forge test --match-test <name>`) against this repository is best;
4. your name or handle and a payout address, if the report is for the hackathon challenge.

We confirm receipt and keep you updated while we verify and fix it.

## Scope

| In scope | |
|---|---|
| Source | `contracts/evm/**` at commit `a1c5af2` of this repository (Telegraph monorepo `a6269ded`) |
| Deployment | the Ethereum Sepolia diamond `0x72a70e949362670Bf8bceAd24eFC5b8f950aa08b` and the facets listed in `deployments/sepolia.json` |

Out of scope: `contracts/script` and `contracts/tests` (tooling), `contracts/lib` (forge-std, OpenZeppelin),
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
