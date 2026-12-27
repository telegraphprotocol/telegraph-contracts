# Telegraph contracts

The Telegraph protocol's on-chain contracts: one EIP-2535 diamond with its facets and libraries,
the deploy and upgrade scripts, and the Foundry tests. Payments settle in USDC.

Source: the Telegraph monorepo at commit `258832b9` (27 Dec 2026, the security fixes from the first
two rounds of reports), synced to this repo at `86e9f4d` / tag `season2-part2-fix2`. Always audit the latest
tag's head. The earlier baseline is tag `season2-part2`; what changed since is listed in
[SECURITY.md](SECURITY.md#fixed-since-season2-part2).

## Layout

| Path | What |
|---|---|
| `contracts/evm` | the diamond, facets (`facets/`), libraries (`libraries/`), interfaces |
| `contracts/script` | deploy (`DeployProd.s.sol`), upgrade (`UpgradeDiamond.s.sol`), intent catalog (`RegisterIntentCatalog.s.sol`, `script/intents/*.json`) |
| `contracts/tests` | Foundry tests, including `tests/adversarial` |
| `pkg/*/testvectors` | hash and proof vectors shared with the node's Go code, read by the tests |
| `deployments/` | deployment records; `sepolia.json` is the live testnet diamond |
| `docs/ops/contracts.md` | every setting, who can call what, and the defaults |
| `docs/ops/mainnet-playbook.md` | deploy, start a node, recover |
| `docs/canonical-intents.md` | the intent catalog |

## Build and test

```bash
git clone --recursive https://github.com/telegraphprotocol/telegraph-contracts
cd telegraph-contracts/contracts
forge build
forge test
```

Solidity 0.8.30, via-IR, `evm_version = prague`. Foundry 1.x.

## Live deployment (Ethereum Sepolia)

| | |
|---|---|
| Diamond | [`0x72a70e949362670Bf8bceAd24eFC5b8f950aa08b`](https://sepolia.etherscan.io/address/0x72a70e949362670Bf8bceAd24eFC5b8f950aa08b) |
| Chain id | 11155111 |
| Facets | upgraded to this code on 22 Dec 2026 (52/52 cut txs); addresses in `deployments/sepolia.json` |

Check it against this checkout: `cd contracts && forge build && cd .. && scripts/mainnet/verify-deployment.sh deployments/sepolia.json`.

## Audit the contracts

Start with [AUDIT_GUIDE.md](AUDIT_GUIDE.md): scope, tools, commands, and how reports are judged.

## Report a vulnerability

Only through GitHub's private reporting:
https://github.com/telegraphprotocol/telegraph-contracts/security/advisories/new
Not by email and not in a public Issue. Details: [SECURITY.md](SECURITY.md).
