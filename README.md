# Telegraph contracts

The Telegraph protocol's on-chain contracts: one EIP-2535 diamond with its facets and libraries,
the deploy and upgrade scripts, and the Foundry tests. Payments settle in USDC.

Source: the Telegraph monorepo at commit `a6269ded` (16 Dec 2026).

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
| Facets | upgraded to this code on 16 Dec 2026; addresses in `deployments/sepolia.json` |

Check it against this checkout: `cd contracts && forge build && cd .. && scripts/mainnet/verify-deployment.sh deployments/sepolia.json`.

## Report a vulnerability

Privately, never in a public Issue: see [SECURITY.md](SECURITY.md).
