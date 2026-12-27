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
| Source | `contracts/evm/**` at release tag `season2-part2-fix2` (contracts at commit `86e9f4d`; Telegraph monorepo `258832b9`). Reports against older commits are checked against this tag first. |
| Deployment | the Ethereum Sepolia diamond `0x72a70e949362670Bf8bceAd24eFC5b8f950aa08b` and the facets listed in `deployments/sepolia.json` |

Out of scope: `contracts/script` and `contracts/tests` (tooling), `contracts/lib` (forge-std, OpenZeppelin),
code under `contracts/evm` that the deployment does not use (`evm/test/`, `evm/examples/`, `Port.sol`,
`PortToken.sol`, `Proxy.sol`, `ProxyDataBuilder.sol`, and facets not listed in `deployments/sepolia.json`),
the off-chain node, websites and third-party services, issues that need the owner or another privileged
key to act against the protocol, gas-only optimisations, and anything already listed in
`docs/ops/contracts.md` as a known limit.

## Owner and privileged roles

The owner, the node keys and the watcher key are trusted by design. Upgrades, the emergency withdrawal,
rescue and parameter changes are owner powers. On mainnet they sit behind tiered roles (an AccessManager,
a 48-hour timelock on the most powerful tier that another tier can cancel, and multisig wallets). The
Sepolia diamond has the same tiers since 27 Dec, held by test keys: its owner is the AccessManager in
`deployments/sepolia.json`.
A report that needs one of these keys to act against the protocol is out of scope, as above. A report
that one of these roles can do more than `docs/ops/contracts.md` says it can is in scope.

## Fixed since `season2-part2`

These reports are fixed at `season2-part2-fix2` and live on the Sepolia diamond. Please re-test against
the new tag and reply in your report if something is still open.

- A miner could raise its price after a job was created and take the agent's refund or block the
  resolution. An open job now pays the price from before the raise.
- Anyone could grow the intent list until `addPrefix` and `removePrefix` ran out of gas. Prefix checks
  now read a per-prefix count.
- An agent could set its own charge limit above the default. It is now capped at the default.
- A replaced charge limit stopped counting for challenges after about 9 days, so after a long stall an
  honest root could be challenged. It now counts until a root that covers the change is active.
- Intent names could use any bytes and any length. They are now A-Z, 0-9 and `_`, at most 64 bytes.


These reports are fixed at `season2-part2-fix1` and live on the Sepolia diamond. Please re-test against
the new tag and reply in your report if something is still open.

- A removed intent could be registered again (`removeIntent` now sticks until the admin adds the name back).
- A suspended intent could take new jobs or be retired.
- A stale validator manager handoff offer outlived the validator and could take a later validator's stake.
- A manager change mid-epoch voided in-flight quorum signatures (the set id now changes at the next boundary).
- Manager and operator keys could overlap across validators; one BLS key could back several seats.
- An evicted validator's unbond claim was left out of the MACHINA obligations.
- The lifetime deposit counter (`uint64`) could fill up and block deposits and refunds.
- `challengeSum` accepted a preimage with a wrong domain tag, so a bad root could not be challenged.
- The gas refund could be drained by batching refunded calls from a contract or a delegated (EIP-7702) node key.
- A forfeited intent proposal bond did not reach the treasury.
- `kindOf` read a name ending in `_` differently from `extends`.
- A repeated question key changed an intent spec's fingerprint.
- An updated or deregistered miner left its old `byIntentId` index entry behind.
- `registerWasm` and `deregisterEntity` did not use up a held relayed signature.
- The node key could settle an epoch id near `2^32` and stop `nextEpochToSettle`.

Other open reports are still being worked on; we reply in each report's thread.

## Good-faith testing

Test on a local fork (`anvil --fork-url <Sepolia RPC>`), not against the live testnet diamond. Do not
disrupt the testnet for others, do not access data that is not yours, and stop once the issue is shown.

## Rewards

The Telegraph hackathon (Season II, Part 2) runs a Smart Contract Security challenge for independently
verified vulnerabilities in this scope. Its terms are on the hackathon page at
[anjoman.ai](https://anjoman.ai). Outside that challenge, this is a disclosure policy, not a standing bounty.
