# Contracts: deploy, upgrade and every chain setting

The full rules live in [mainnet-runbook.md](../mainnet-runbook.md) §2 (genesis) and
§6.1 (upgrade). This page has three parts: the order of work and traps (deploy and
upgrade), then **every chain setting** with its anchor (`#c03`, `#c50`, ...). The
dashboard's "How to fix" link for a red chain row lands on that anchor.

Every real deploy or upgrade needs Umar's OK; owner transactions are his to sign.
**Never put a real key in a command, a file or chat.** Examples use placeholders.

## Live testnet reference

| | |
|---|---|
| Network | Ethereum Sepolia, chain id 11155111 |
| Diamond | `0x72a70e949362670Bf8bceAd24eFC5b8f950aa08b` (`deployments/sepolia.json`) |
| Deploy block | 12151179 |
| USDC | mock `0xcc194e1a843B658526D0D5C431f670028582Ae17` (anyone can mint) |

## Shell setup for the commands below

```bash
export RPC=<your Sepolia RPC URL>            # one RPC, used by nothing else during a deploy
export DIAMOND=0x72a70e949362670Bf8bceAd24eFC5b8f950aa08b
export USDC=$(cast call "$DIAMOND" "usdcToken()(address)" --rpc-url "$RPC")
RD=(--rpc-url "$RPC")                        # reads
OWN=(--rpc-url "$RPC" --account owner)       # owner writes; keystore "owner", password asked at the prompt
```

Keys never go on a command line (`ps` and shell history show it). Import each signing key once into an
encrypted Foundry keystore, pasting it at the hidden prompt: `cast wallet import owner --interactive`
(likewise `new-owner`, `funder`, `treasury`). Commands then use `--account <name>`. `--private-key` is only for anvil dev keys.

On mainnet the owner is a Safe: do not use `OWN`. Build the same call as a Safe
transaction (`cast calldata "<signature>" args...` gives the data) and sign it in the Safe.
Owner writes on Sepolia/mainnet add `--gas-estimate-multiplier 110` when a send is large.

## Testnet vs mainnet at a glance

| | Testnet (Sepolia) | Mainnet (Ethereum 1, Base 8453, Monad 143: one node per chain) |
|---|---|---|
| Owner | one EOA today (warning) | **Safe multisig**, not the node key (C01) |
| Treasury | same EOA today | **its own Safe**, not owner, not deployer (C07) |
| Ledger charge cap | must be > 0 (live is 0: fix, C50) | **> 0, required**; node refuses to start at 0 |
| Admin import | close it when the import is done (C12) | closed or not installed; row fails if open |
| Node signing | raw key allowed | **Clef only**; raw keys refused |
| x402 facilitator | Base Sepolia to Treasury (temporary) | one per quoted network (mainnet-runbook §1.2); **refund path for paid-but-undelivered is not built** (C73) |
| Values (fees, bonds, limits) | as in DeployProd | **value: Ahmad to set** |

The node enforces the mainnet column at start (`pkg/mainnet/guard.go`) when `CHAIN_ID` is a live
chain (any but 31337, 31338, 11155111, 84532, 10143, 43113) or `TELEGRAPH_NETWORK=mainnet`.

## Before anything

- Build in `contracts/`, never at the repo root: `cd contracts && forge clean && forge build`.
  The root `foundry.toml` targets an older EVM and fails after ~2.5 min (`tstore`/`mcopy`
  "only available for Cancun"). Missing `contracts/lib/*`:
  `git submodule update --init contracts/lib/forge-std contracts/lib/openzeppelin-contracts`.
  A cold build takes several minutes and ~3 GB of RAM (via-IR).
- Build once and run every script against that one build (the "step-0 build" below): via-IR
  output depends on which files compile together, so per-script builds can deploy bytecode
  that matches no artifact.
- Sepolia runs Glamsterdam gas rules (contract code ~7x, new storage ~5x dearer) and every
  chain caps a transaction at 16,777,216 gas. Forge's own simulation does not know this, so
  on Sepolia and mainnet every broadcast uses
  `--skip-simulation --gas-estimate-multiplier 110 --slow`. Check sizes first:
  `python3 scripts/mainnet/check-deploy-gas.py` (every facet and library must say ok).
- One RPC, used by nothing else during the deploy. A public RPC rate limit (HTTP 429)
  stopped the 17 Nov deploy halfway.

## Fresh deploy (new diamond)

1. **Rehearse on a fork** with the exact command, then on real chain:
   ```bash
   anvil --fork-url "$RPC" --chain-id <chain> --port 8891 &     # fork; nothing leaves your machine
   cd contracts && <the step 2 command with --rpc-url http://127.0.0.1:8891>
   ```
2. **DeployProd** (env values: the [per-chain table](#per-chain-deploy-values-deployprod-env) below; the guardian is
   required off the test chains, Sepolia adds `KEEP_MIGRATION_OPEN=true` when miners are imported; a test
   chain adds `GENESIS_BLS_BYPASS=true` for a single node without a validator, a live chain refuses it):
   ```bash
   PRIVATE_KEY=<deployer> USDC_ADDRESS=<usdc> SETTLEMENT_ORACLE=<node address> \
   VALIDATOR_STAKE_TOKEN=<stake token> VALIDATOR_MANAGER=<validator manager> \
   TREASURY=<treasury> JOB_BASE_PRICE_USDC=<price> AGENT_CHARGE_LIMIT_USDC=<limit> \
   LEDGER_CHARGE_CAP_USDC=<cap> GAS_REFUND_MAX_PRICE_WEI=<wei> LEDGER_GUARDIAN=<watcher address> \
     forge script script/DeployProd.s.sol:DeployProd --rpc-url "$RPC" \
     --broadcast --slow --skip-simulation --gas-estimate-multiplier 110
   ```
   If it stops partway, run the same command with `--resume`. **Never without `--resume`**:
   that deploys a second diamond. Record the diamond address and the deploy block (the
   first receipt in `broadcast/DeployProd.s.sol/<chain>/run-latest.json`).
3. **Intent catalog**, once per file: until it runs, every `registerMiner` reverts.
   ```bash
   for f in general deterministic fx_now judgment security weather_check; do
     PRIVATE_KEY=<deployer> DIAMOND_ADDRESS=<diamond> INTENTS_FILE=script/intents/$f.json \
       forge script script/RegisterIntentCatalog.s.sol:RegisterIntentCatalog --rpc-url "$RPC" \
       --broadcast --slow --skip-simulation --gas-estimate-multiplier 110
   done
   ```
4. **Record and verify**: addresses in `deployments/<net>.json`, then, with the same env as step 2,
   `scripts/mainnet/verify-deployment.sh deployments/<net>.json` (needs the step-0 build). It checks every
   value in the per-chain table; then the node's `/ops/status.json` shows the same values as chain rows.
5. **Owner steps** each release adds (a new facet's settings, gas pool, refund cap): they
   are listed in that PR's "Deployment and compatibility" section (older PRs: the prdoc "Rollout" section). Do them while the deployer is still
   the owner, then hand the owner over (`transferOwnership` + `acceptOwnership`, runbook
   §2 step 6).
   **Base** (Route C, Ahmad 18 Dec), in this order after step 3:
   - Validator seat (decision 2, no bypass): print the proof for the manager with
     `BLS_PRIVATE_KEY=<operator BLS key> go run ./cmd/blspop -manager <validator manager>`, then with the
     manager's key (`SENDER` for a hardware wallet, else `MANAGER_KEY`) and one whole stake token:
     If the node address is not the manager, send `approveOperatorManager(<manager>)` from the node key first (fund it; Clef does not sign this, use its key file). Then `DIAMOND_ADDRESS=<diamond> OPERATOR_ADDRESS=<node address> BLS_PUBKEY=<..> BLS_POP=<..> forge script script/SeatValidator.s.sol:SeatValidator --rpc-url "$RPC" --broadcast`.
     It needs no owner, so it can also run after the handover.
   - Handover, last: `PRIVATE_KEY=<deployer> DIAMOND_ADDRESS=<diamond> TIER1_ROOT=<..> TIER1_CANCELLER=<..> TIER2_ECON=<..> TIER3_EMERGENCY=<a,b> TIER4_CATALOG=<..> forge script script/SetupAccessManager.s.sol:SetupAccessManager --rpc-url "$RPC" --broadcast --slow`.
     The AccessManager then owns the diamond and the deployer keeps no right; every owner step after it goes
     through the manager by tier (tier 1 waits 48 h).
   - Rehearsal of the whole order on a Base fork, with every value and tier rule checked:
     `scripts/mainnet/base-fork-deploy.sh`.
6. **Node**: `CHAIN_SYNC_BLOCK=<deploy block>` in its `.env` before its first start,
   then [node-setup.md](node-setup.md). Without it the node starts at the chain head and
   never sees the registrations the deploy made.

Local practice run: `scripts/ops/local-node.sh up` does steps 2-3 and 6 on anvil with the
same scripts (no Glamsterdam pricing there: anvil cannot emulate it).

## Facet upgrade

The order never changes: **node first, then the cut, rehearsed on a fork first.**

1. **Release the node** that knows the new events (maintenance.md §3). A node that
   misses an event drifts until a resync.
2. **Storage check** (CI runs it too); every change must be an append:
   ```bash
   cd contracts
   forge inspect tests/StorageLayout.t.sol:StorageLayoutHarness storageLayout --json > /tmp/layout.json
   python3 ../scripts/mainnet/check-storage-layout.py /tmp/layout.json tests/storage-layout.json
   ```
3. **Dry run** against the live diamond (reads only):
   ```bash
   cd contracts
   DRY_RUN=true DIAMOND_ADDRESS=<diamond> forge script script/UpgradeDiamond.s.sol --sig "upgrade()" --fork-url "$RPC"
   ```
   Check the Add / Replace / Remove counts against the PR.
4. **Fork rehearsal**, with the real owner impersonated:
   ```bash
   anvil --fork-url "$RPC" --port 8891 &
   cast rpc anvil_impersonateAccount <owner> --rpc-url http://127.0.0.1:8891
   cast rpc anvil_setBalance <owner> 0x56BC75E2D63100000 --rpc-url http://127.0.0.1:8891
   SENDER=<owner> DIAMOND_ADDRESS=<diamond> forge script script/UpgradeDiamond.s.sol --sig "upgrade()" \
     --rpc-url http://127.0.0.1:8891 --unlocked --broadcast --slow
   python3 ../scripts/mainnet/check-deploy-gas.py --local http://127.0.0.1:8891 \
     --broadcast broadcast/UpgradeDiamond.s.sol/<chain>/upgrade-latest.json   # each tx under the cap on the real chain
   ```
   Then point a test node at the fork (never at the real chain with a live key) and run
   one paid ask and one epoch. `scripts/mainnet/fork-rehearsal.sh` does a full rehearsal
   (genesis, node, paid traffic, ledger cases) when the change touches the money path.
5. **Real cut** while the owner is a key: the step-4 command with `--rpc-url "$RPC"`,
   `PRIVATE_KEY=<owner>`, `--skip-simulation --gas-estimate-multiplier 110`. Once the owner
   is a Safe: add `SAFE=<safe>`; forge deploys the facets and writes
   `safe-upgrade/1-of-3.json` .. `3-of-3.json` for the Safe UI (runbook §6.1;
   rehearse with `scripts/mainnet/safe-upgrade-rehearsal.sh`).
6. **Check**: the loupe routes the new facet addresses, `paused()` is false,
   `verify-deployment.sh` passes, the node log shows the new events being read.

Upgrades are one-way where storage moved: roll forward, never cut older facets back in.

## Handy reads

```bash
cast call <diamond> 'owner()(address)' --rpc-url "$RPC"
cast call <diamond> 'settlementOracle()(address)' --rpc-url "$RPC"
cast call <diamond> 'paused()(bool)' --rpc-url "$RPC"
cast call <diamond> 'stateSequence()(uint256)' --rpc-url "$RPC"
cast call <diamond> 'minerCount()(uint256)' --rpc-url "$RPC"
```

## Per-chain deploy values (DeployProd env)

Every variable `contracts/script/DeployProd.s.sol` reads, its value on each launch chain, who decided it, and what
checks it after the deploy: the dashboard row (`/ops/status.json`, the node's `chaincfg` poll) and the
`scripts/mainnet/verify-deployment.sh` line. Pass the chain's column as env to DeployProd, and the same env to
`verify-deployment.sh`: it compares each value with it (unset = the DeployProd default below). Defaults are beta 3's
live values (Sepolia, read 10 Dec 2026) unless marked. **Ahmad pending** = the default ships unless Ahmad sets
another value before the deploy. On a test chain (31337, 11155111, 84532) the charge limit and cap, block spacing,
veto window and refund cap are off unless given; every other chain is "live".

| Variable | Sets | Ethereum (1) | Base (8453) | Monad (143) | Decided | Checked by |
|---|---|---|---|---|---|---|
| `PRIVATE_KEY` | the deployer: a fresh hot key never used on a testnet, retired after the handover | own key | own key | own key | runbook §2 | [C01](#c01), [C02](#c02) after the handover; verify `diamond owner` |
| `USDC_ADDRESS` | settlement token (6 decimals, must have code) | `0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48` | `0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913` | `0x754704Bc059F8C67012fEd69BC8A327a5aafb603` | Circle's USDC | [C61](#c61); verify `USDC is Circle's`, `diamond usdcToken` |
| `SETTLEMENT_ORACLE` | the node key; not the deployer | that chain's node key | same | same | one node per chain (Umar, 9 Dec) | [C03](#c03); verify `settlement oracle (node key)` |
| `VOLUME_ORACLE` | volume pusher | unset (= node key) | unset | unset | beta 3 default | [C04](#c04); verify `volume oracle is the node key` |
| `TREASURY` | Treasury; not the deployer | Treasury Safe | Treasury Safe | Treasury Safe | owner-tier plan | [C07](#c07); verify `Treasury` |
| `LEDGER_GUARDIAN` | the watcher key (veto, halt); required live | watcher key | watcher key | watcher key | runbook §2a | [C06](#c06); verify `ledger guardian` |
| `GENESIS_BLS_BYPASS` | BLS bypass; test chains only, refused on a live chain | unset | unset | unset | Ahmad 18 Dec, decision 2: no bypass | [C14](#c14); verify `BLS bypass (epoch, job)` |
| `VALIDATOR_STAKE_TOKEN`, `VALIDATOR_MANAGER` | validator stake token (`setMachina`) and the manager whose seat is approved; both required live | stake token, our validator manager | same | same | **Ahmad pending** (stake token) | [C14](#c14); verify `validatorSeatApproved(manager)` before `SeatValidator`, then `isActiveValidator(operator)` |
| `BOND_ATTESTER` | bonds-from-escrow co-signer | unset (= node key) | unset | unset | Ahmad 18 Dec, decisions 9/16 | `escrowBondAttester` (storage slot 0 of `telegraph.escrowbond.v1`) |
| `KEEP_MIGRATION_OPEN` | keep miner import open | unset (closed) | unset | unset | nothing to migrate on mainnet | [C11](#c11); verify `migration import closed` |
| (none) | AdminImportFacet is never routed by DeployProd | not routed | not routed | not routed | audit F3 | [C12](#c12); verify `admin import not routed` |
| `JOB_BASE_PRICE_USDC` | job price, micro-USDC; required live | `1000000` (1 USDC) | `1000000` | `1000000` | **Ahmad pending** (beta 3 value) | [C26](#c26); verify `job base price` |
| `JOB_CALLBACK_GAS` | a job callback's gas | `500000` | `500000` | `500000` | Umar, 10 Dec | [C36](#c36); verify `job callback gas` |
| `MINER_BOND_USDC`, `MINER_BOND_ADDITIONAL_USDC`, `MINER_BOND_BULK_USDC`, `MINER_BOND_FULL_PRICE_INTENTS`, `BOND_RELEASE_DELAY_SECONDS` | miner bond | `1000000`, `100000`, `100000`, `9`, `172800` | same | same | Ahmad 18 Dec (1 / 0.10, no volume discount) | [C20](#c20); verify `miner bond params` |
| `ADAPTER_BOND_USDC`, `CONTRIBUTOR_BOND_USDC` | entity bonds | `1000000`, `1000000` | same | same | Ahmad 18 Dec (adapter bond 1) | [C22](#c22); verify `entity bonds` |
| `INTENT_PROPOSAL_BOND_USDC`, `INTENT_PROPOSAL_KEEP_ON_REJECT`, `INTENT_REGISTER_BOND_USDC` | intent bonds | `1000000`, `false`, `1000000` | same | same | **Ahmad pending** (beta 3 default) | [C23](#c23), [C24](#c24); verify `intent proposal params`, `intent registration bond` |
| `DEMAND_TIER_THRESHOLDS`, `DEMAND_TIER_MULTIPLIERS_BPS` | demand pricing, 4 values each | `1000,10000,100000,1000000` and `10000,10000,10000,10000` | same | same | Ahmad 18 Dec (1x) | [C27](#c27); verify `demand tiers` |
| `WITHDRAW_BLOCKS`, `WITHDRAW_FALLBACK_SECONDS`, `JOB_CANCEL_DELAY_SECONDS`, `UNBOND_PERIOD_SECONDS`, `MINER_MIN_PRICE_USDC`, `VALIDATOR_MIN_STAKE_USD` | protocol params | `2`, `604800`, `3600`, `1814400`, `1000`, `0` | same | same | Ahmad 18 Dec (fallback 7 d, cancel 1 h, unbond 21 d, miner floor 0.001) | [C28](#c28); verify `protocol params` |
| `VALIDATOR_BPS`, `EVALUATOR_BPS`, `ADAPTER_BPS` | revenue split | `2000`, `4000`, `3750` | same | same | Ahmad 18 Dec, decision 3 (40/25/15/20) | [C28](#c28), [C29](#c29); verify `protocol params` |
| `BLOCK_MIN_SPACING_SECONDS` | least time between blocks; at most half the node's epoch | `21600` (6 h) | `21600` | `21600` | Ahmad 18 Dec, decision 6 | [C40](#c40); verify `block spacing` |
| node `EPOCH_DURATION_SECONDS` (not DeployProd) | the node's epoch | `43200` (12 h) | same | same | Ahmad 18 Dec, decision 6 | [C44](#c44), [C40](#c40) |
| `ENTITLEMENT_ACTIVATION_DELAY` | veto window; at least 6 h live, at most 15 spacings | `43200` (12 h) | `43200` | `43200` | Ahmad 18 Dec, decision 6 | [C45](#c45); verify `activation delay` |
| `AGENT_CHARGE_LIMIT_USDC` | default charge limit per agent per root; required live, not 0 | `1000000000` (1,000 USDC) | same | same | **Ahmad pending** | [C51](#c51); verify `default charge limit` |
| `LEDGER_CHARGE_CAP_USDC` | most all agents may be charged per root; required live, not 0 | `5000000000` (5,000 USDC) | same | same | **Ahmad pending** | [C50](#c50); verify `ledger charge cap` |
| `GAS_REFUND_MAX_PRICE_WEI` | the node key's refund price cap; required live | `50000000000` (50 gwei) | `50000000000` | **`200000000000` (200 gwei)** | Umar, 10 Dec | [C30](#c30), [C35](#c35); verify `gas refund cap`, `gas refund cap vs base fee` |
| `GAS_REFUND_OVERHEAD` | refund overhead | unset (36,000) | unset | unset | beta 3 default | [C30](#c30); verify `gas refund overhead` |
| (none) | owner setter bounds (`paramBounds()`) | contract defaults: 10x, 1,000 gwei, 100 USDC, miners 20% | same | same | Umar, 10 Dec | [C34](#c34); verify `param bounds` |
| `DISTRIBUTION_CONTRACT` | legacy | unset | unset | unset | legacy | [C64](#c64) |
| `START_CHAIN`, `CHAIN_ID`, `TOKEN_NAME`, `TOKEN_SYMBOL`, `ENTRY_ADDRESS`, `ENTRY_FEE` | legacy `initializeDiamond` arguments (`ViewFacet.chainId()` reads `block.chainid`) | unset | `CHAIN_ID=8453`, `START_CHAIN=Base`, rest unset | unset | legacy | none |

Fit checks with these values: spacing 4 h is half an 8 h epoch (a shorter epoch needs a lower spacing); 6 h veto window is
at most 15 x 4 h; cap 5,000 >= limit 1,000 USDC; refund cap within its 1,000 gwei bound and above each chain's base
fee (Monad ~100 gwei); job price 1 <= 100 USDC; miners 40% >= 20%; callback 500k within 50k-2M.

## Chain settings

Each item: what it is, expected value per network, the command that sets it, and the read that verifies it. `${OWN[@]}` and `${RD[@]}` are defined above.

### 1. Ownership and roles

<a id="c01"></a>
#### C01: Owner is the right kind of key

- **What:** `owner()` is the one address that can do owner actions (diamondCut, setters, vetoes, emergency withdraw). ERC-173, two-step handover, no renounce (`LibDiamond.sol:52-76`).
- **Testnet:** Live: one EOA (`0xC0A3...6e2e`, also Treasury). Row is a warning (`warn`).
- **Mainnet:** A Safe multisig (a contract), never the node key. Row fails on mainnet if it is an EOA or equals the node signer (`pkg/mainnet/guard.go:253-264`). On Base mainnet (Route C) the owner is an OpenZeppelin `AccessManager` with four tier roles (`contracts/script/SetupAccessManager.s.sol`): tier 1 waits 48 h and a separate canceller can cancel; holders call `AccessManager.execute(diamond, calldata)`.
- **Set:** Owner proposes, new owner accepts:
  `cast send "$DIAMOND" "transferOwnership(address)" "$NEW_OWNER" "${OWN[@]}"`
  then, from `$NEW_OWNER` (on mainnet: a Safe transaction): `cast send "$DIAMOND" "acceptOwnership()" --rpc-url "$RPC" --account new-owner`
- **Verify:** `cast call "$DIAMOND" "owner()(address)" "${RD[@]}"` and `cast code <that address> "${RD[@]}"` (a Safe prints long hex; an EOA prints `0x`)
- **Dashboard:** row `C01` turns green.

<a id="c02"></a>
#### C02: No ownership handoff left pending

- **What:** `pendingOwner()` is the address named by `transferOwnership` that has not yet accepted.
- **Testnet:** Zero. Non-zero is a warning (a handoff is waiting).
- **Mainnet:** Zero after the Safe handover. Fails if it equals the node signer (`guard.go:253-264`).
- **Set:** To cancel a pending handoff: `cast send "$DIAMOND" "transferOwnership(address)" 0x0000000000000000000000000000000000000000 "${OWN[@]}"` (0 cancels, `LibDiamond.sol:62-66`). To finish it, the new owner calls `acceptOwnership()` (see C01).
- **Verify:** `cast call "$DIAMOND" "pendingOwner()(address)" "${RD[@]}"`
- **Dashboard:** row `C02` turns green.

<a id="c03"></a>
#### C03: Settlement oracle is the node signer

- **What:** `settlementOracle()` is the one key whose `submitEpoch` the diamond accepts. If it is not the key the node signs with, no epoch settles.
- **Testnet:** The node signer address (live: `0x71cA...84d0`).
- **Mainnet:** The Clef account address of the node (`VALIDATOR_ADDRESS`). The guard stops the node at start if they differ (`guard.go:244-252`).
- **Set:** At deploy: `SETTLEMENT_ORACLE=<node address>` in the DeployProd command (contracts.md, DeployProd). Later: `cast send "$DIAMOND" "setSettlementOracle(address)" "$NODE_ADDR" "${OWN[@]}"` (`LibSettlementConfigOps.sol:29-31`).
- **Verify:** `cast call "$DIAMOND" "settlementOracle()(address)" "${RD[@]}"` must equal the node signer; the node log prints its signer at start.
- **Dashboard:** row `C03` turns green.

<a id="c04"></a>
#### C04: Volume oracle is the node signer

- **What:** `volumeOracle()` may push intent volumes (demand pricing). With no settlement oracle it could also settle.
- **Testnet:** Same as the settlement oracle (DeployProd default, `DeployProd.s.sol:191`).
- **Mainnet:** Same key as C03, never the deployer (`DeployProd.s.sol:192`).
- **Set:** At deploy: `VOLUME_ORACLE=<addr>` (default: the settlement oracle). Later: `cast send "$DIAMOND" "setVolumeOracle(address)" "$NODE_ADDR" "${OWN[@]}"`.
- **Verify:** `cast call "$DIAMOND" "volumeOracle()(address)" "${RD[@]}"`
- **Dashboard:** row `C04` turns green.

<a id="c05"></a>
#### C05: Bond attester matches the node when BOND_FROM_ESCROW is on

- **What:** `bondFromEscrowConfig()` returns (attester, enabled). A miner bond paid from escrow needs the attester's signature; the node signs it only if it is that attester (`pkg/engine/setup.go:949`).
- **Testnet:** If the node env `BOND_FROM_ESCROW=true`: enabled and attester = node signer. If the env is off: informational.
- **Mainnet:** Whether `BOND_FROM_ESCROW` ships on mainnet is undecided (Umar). Under Clef the bond attestation (EIP-712) has no signing rule yet, so keep it off until that exists (MAINNET-PLAN 2.3).
- **Set:** `cast send "$DIAMOND" "setBondAttester(address)" "$ATTESTER" "${OWN[@]}"` (`EscrowBondFacet.sol:103`). A fresh facet is added with `contracts/script/AddEscrowBondFacet.s.sol` (`BOND_ATTESTER=<addr>`).
- **Verify:** `cast call "$DIAMOND" "bondFromEscrowConfig()(address,bool)" "${RD[@]}"`
- **Dashboard:** row `C05` turns green.

<a id="c06"></a>
#### C06: Ledger guardian (the watcher key) is set

- **What:** `ledgerGuardian()` is the key `cmd/ledgerwatch` signs with. It may veto pending roots and pause (`guardianHalt`), and it attests verified roots (`attestRootsThrough`): with an activation delay above 0 no root activates without that attestation or the owner's `approveRootsThrough`. It cannot unpause or spend. The owner cannot act as the guardian.
- **Testnet:** Non-zero, not the node signer (live: `0x1857...35c6`). Warning if equal to the node signer.
- **Mainnet:** Non-zero and its own Clef account. DeployProd refuses a live deploy without it (`DeployProd.s.sol:381`).
- **Set:** At deploy: `LEDGER_GUARDIAN=<watcher address>`. Later: `cast send "$DIAMOND" "setLedgerGuardian(address)" "$WATCHER" "${OWN[@]}"` (`LedgerFacet.sol:137`).
- **Verify:** `cast call "$DIAMOND" "ledgerGuardian()(address)" "${RD[@]}"`
- **Roots stop going live:** Roots wait for the watcher's `attestRootsThrough`, and the ring holds 16. First check that the watcher is running and read its alert. Set your own alert at 4 and at 8 roots waiting (`rootsVerifiedThrough()` against the newest sequence); the watcher does not raise it. At 12 the owner reviews the waiting roots and decides on `approveRootsThrough(seq)`, sent by someone other than the watcher operator; then activation goes on. After a watcher halt, do not unpause until the cause is known.
- **Dashboard:** row `C06` turns green.

<a id="c07"></a>
#### C07: Treasury is set, and on mainnet is not the owner

- **What:** `getTreasury()` receives the validator share and protocol fees (`claimProtocolFees` pays only it).
- **Testnet:** Non-zero. Live: same EOA as the owner (warning).
- **Mainnet:** Its own Safe, not the owner and not the deployer. DeployProd refuses a live deploy with `TREASURY == deployer` (`DeployProd.s.sol:142`); the node refuses a zero Treasury (`guard.go:299`).
- **Set:** At deploy: `TREASURY=<safe>`. Later: `cast send "$DIAMOND" "setTreasury(address)" "$TREASURY" "${OWN[@]}"` (`TreasuryFacet.sol:36`).
- **Verify:** `cast call "$DIAMOND" "getTreasury()(address)" "${RD[@]}"`
- **Dashboard:** row `C07` turns green.

<a id="c08"></a>
#### C08: Registration approver, Tier 5 approval key (optional)

- **What:** `registrationApprover()` (Tier 5, the approval key; signs only, holds no role) signs approvals for curated registrations (`registerCollectorApproved`, `registerIntentApproved`). Zero disables them; `disableRegistrationApprovals()` (tier 3) zeroes it at once. DeployProd never sets it.
- **Testnet:** Zero is fine while approvals are unused (informational). Decision D6 in the readiness spec: intended or missing?
- **Mainnet:** Same decision. If used: a team key that is not the node key (`scripts/mainnet/approve-registration.sh`).
- **Set:** `cast send "$DIAMOND" "setRegistrationApprover(address)" "$APPROVER" "${OWN[@]}"` (`MinerRegistryFacet.sol:510`).
- **Verify:** `cast call "$DIAMOND" "registrationApprover()(address)" "${RD[@]}"`
- **Dashboard:** row `C08` turns green.

<a id="c09"></a>
#### C09: Node signer has gas

- **What:** The node pays gas for `submitEpoch`, root proposals and keeper calls. Same measure as the `node_gas` check (`main.go:1258`).
- **Testnet:** At least `MIN_NODE_WEI` (default 0.01 ETH). Warn under 2x, fail under 1x.
- **Mainnet:** Same, plus a top-up routine owned by the operator.
- **Set:** Send ETH to the node signer address from a funded wallet: `cast send "$NODE_ADDR" --value 0.05ether --rpc-url "$RPC" --account funder`. Raise the threshold with the env `MIN_NODE_WEI` ([env](node-setup.md#env-min_node_wei)).
- **Verify:** `cast balance "$NODE_ADDR" "${RD[@]}" --ether`
- **Dashboard:** row `C09` turns green.

### 2. Pause and open/closed switches

<a id="c10"></a>
#### C10: Diamond is not paused

- **What:** `paused()`: when true, every node-key money path stops (epoch submit, roots, job resolution, x402 credits). Users can still deposit and withdraw (`LibPause.sol:5-9`).
- **Testnet:** false.
- **Mainnet:** false. Pausing is the first move in an incident (mainnet-runbook.md section 5); this row turns red and shows a banner while it is true.
- **Set:** Pause: `cast send "$DIAMOND" "pause()" "${OWN[@]}"`. Resume: `cast send "$DIAMOND" "unpause()" "${OWN[@]}"` (separate selectors so the access manager gives them to different tiers). The watcher key can also halt (`guardianHalt()`) but cannot resume.
- **Verify:** `cast call "$DIAMOND" "paused()(bool)" "${RD[@]}"`
- **Dashboard:** row `C10` turns green.

<a id="c11"></a>
#### C11: Miner migration is closed

- **What:** `migrationOpen()`: true only while a deploy that imports miners is running (`KEEP_MIGRATION_OPEN`).
- **Testnet:** false after launch (warning if true).
- **Mainnet:** false at genesis.
- **Set:** `cast send "$DIAMOND" "closeMigration()" "${OWN[@]}"` (`MinerRegistryFacet.sol:311`).
- **Verify:** `cast call "$DIAMOND" "migrationOpen()(bool)" "${RD[@]}"`
- **Dashboard:** row `C11` turns green.

<a id="c12"></a>
#### C12: Admin import is closed

- **What:** `adminImportOpen()`: AdminImportFacet lets the owner import WASMs and miners and force the USDC token. One-way: `closeAdminImport` ends it for good (`AdminImportFacet.sol:107`). DeployProd never routes it on mainnet.
- **Testnet:** Should be false once the import is done. Live today: true (finding F3). Warning on testnet.
- **Mainnet:** not routed (DeployProd never routes it: the row reads `facetAddress(adminImportOpen)` = 0 and is green), or false. Row fails if true.
- **Set:** `cast send "$DIAMOND" "closeAdminImport()" "${OWN[@]}"`. One-way: do it only when the import is finished.
- **Verify:** `cast call "$DIAMOND" "facetAddress(bytes4)(address)" 0x39d1882d "${RD[@]}"` (0x0 = not routed), else `cast call "$DIAMOND" "adminImportOpen()(bool)" "${RD[@]}"`
- **Dashboard:** row `C12` turns green.

<a id="c13"></a>
#### C13: Validator registration is closed

- **What:** `validatorRegistrationOpen()`: while true anyone could join the validator set and stall settlement (`guard.go:303`).
- **Testnet:** false (one validator runs). Warning if true.
- **Mainnet:** false. Fails if true.
- **Set:** `cast send "$DIAMOND" "setValidatorRegistrationOpen(bool)" false "${OWN[@]}"`.
- **Verify:** `cast call "$DIAMOND" "validatorRegistrationOpen()(bool)" "${RD[@]}"`
- **Dashboard:** row `C13` turns green.

<a id="c14"></a>
#### C14: BLS bypass state matches the node

- **What:** `blsBypass()` returns (epoch, job). With bypass on, the node key alone settles (behind the veto window). With it off the node needs `BLS_PRIVATE_KEY` and a validator set.
- **Testnet:** (true, true) when deployed with `GENESIS_BLS_BYPASS=true` (test chains only).
- **Mainnet:** (false, false): no bypass (Ahmad 18 Dec, decision 2). DeployProd refuses `GENESIS_BLS_BYPASS` on a live chain, approves the seat of `VALIDATOR_MANAGER`, and `SeatValidator.s.sol` registers our validator with its BLS proof (`cmd/blspop` prints it). The node runs with `BLS_PRIVATE_KEY`. The BLS code is unaudited (commit `cd42e656`).
- **Set:** At deploy: leave `GENESIS_BLS_BYPASS` unset. Then the validator seat (see [Fresh deploy](#fresh-deploy-new-diamond), Base steps).
- **Verify:** `cast call "$DIAMOND" "blsBypass()(bool,bool)" "${RD[@]}"`
- **Dashboard:** row `C14` turns green.

<a id="c15"></a>
#### C15: Blacklist (no getter)

- **What:** `isBlacklisted(address)` answers per address only. There is no list or count on chain; the set can only be rebuilt from `BlacklistSet` events.
- **Testnet:** Row shows `no_getter`. Nothing to set.
- **Mainnet:** Same. Circle can also blacklist the diamond or Treasury; `scripts/mainnet/audit.sh` reads `isBlacklisted` for both.
- **Set:** Block one wallet: `cast send "$DIAMOND" "blacklistWallet(address)" "$WALLET" "${OWN[@]}"`; undo with `unblacklistWallet(address)`.
- **Verify:** `cast call "$DIAMOND" "isBlacklisted(address)(bool)" "$WALLET" "${RD[@]}"`
- **Dashboard:** row `C15` turns green.

### 3. Fee, price and bond parameters

Values here are product decisions. Where Ahmad has not confirmed a value for mainnet, the line says so and no value is given.

<a id="c20"></a>
#### C20: Miner bond parameters

- **What:** `minerBondParams()` returns (baseUsd, additionalUsd, bulkUsd, fullPriceIntents, releaseDelay). USD in 6 decimals. The node refuses mainnet if baseUsd or fullPriceIntents is 0 (`guard.go:308-311`).
- **Testnet:** DeployProd sets $1, $0.10, $0.07, 9 intents, 2 days (`DeployProd.s.sol:283-292`). Live matches.
- **Mainnet:** value: Ahmad to set. Do not ship the testnet numbers to mainnet unconfirmed.
- **Set:** At deploy: `MINER_BOND_USDC`, `MINER_BOND_ADDITIONAL_USDC`, `MINER_BOND_BULK_USDC`, `MINER_BOND_FULL_PRICE_INTENTS`, `BOND_RELEASE_DELAY_SECONDS` (DeployProd env). Later: `cast send "$DIAMOND" "setMinerBondParams((uint64,uint64,uint64,uint32,uint32))" "($BASE,$ADD,$BULK,$FULL,$DELAY)" "${OWN[@]}"` (`LibMinerBondOps.sol:41`).
- **Verify:** `cast call "$DIAMOND" "minerBondParams()((uint64,uint64,uint64,uint32,uint32))" "${RD[@]}"`
- **Dashboard:** row `C20` turns green.

<a id="c21"></a>
#### C21: Bond quote works

- **What:** `quoteMinerBond(1)` returns (usd, usdc) for one intent. Proves the bond converts to USDC.
- **Testnet:** usd = baseUsd, usdc > 0 (USD-fixed, 1:1 USDC). Fails if usdc is 0.
- **Mainnet:** Same.
- **Set:** Nothing to set. It follows C20 and the USDC token (C61).
- **Verify:** `cast call "$DIAMOND" "quoteMinerBond(uint256)(uint256,uint256)" 1 "${RD[@]}"`
- **Dashboard:** row `C21` turns green.

<a id="c22"></a>
#### C22: Adapter and contributor bonds

- **What:** `entityBonds()` returns (adapterUsd, contributorUsd, adapterUsdc, contributorUsdc).
- **Testnet:** DeployProd: adapter $0.10 (Ahmad, 2 Dec), contributor $1 (`DeployProd.s.sol:293-296`). Live: (100000, 1000000).
- **Mainnet:** value: Ahmad to set.
- **Set:** `cast send "$DIAMOND" "setEntityBonds(uint64,uint64)" "$ADAPTER_USD" "$CONTRIBUTOR_USD" "${OWN[@]}"` (`LibEntityBondOps.sol:40`).
- **Verify:** `cast call "$DIAMOND" "entityBonds()(uint64,uint64,uint256,uint256)" "${RD[@]}"`
- **Dashboard:** row `C22` turns green.

<a id="c23"></a>
#### C23: Intent proposal bond

- **What:** `intentProposalParams()` returns (proposalUsd, keepBondOnReject).
- **Testnet:** DeployProd: $1, returned on rejection. Live: (1000000, false).
- **Mainnet:** value: Ahmad to set.
- **Set:** `cast send "$DIAMOND" "setIntentProposalParams(uint64,bool)" "$USD" false "${OWN[@]}"` (`IntentCatalogFacet.sol:261`).
- **Verify:** `cast call "$DIAMOND" "intentProposalParams()(uint64,bool)" "${RD[@]}"`
- **Dashboard:** row `C23` turns green.

<a id="c24"></a>
#### C24: Intent registration bond

- **What:** `registerIntentUsd()`: the bond held while an intent registered without approval exists.
- **Testnet:** DeployProd: $1 (`DeployProd.s.sol:302`). Live: 1000000.
- **Mainnet:** value: Ahmad to set.
- **Set:** `cast send "$DIAMOND" "setRegisterIntentUsd(uint64)" "$USD" "${OWN[@]}"` (`IntentCatalogFacet.sol:223`).
- **Verify:** `cast call "$DIAMOND" "registerIntentUsd()(uint64)" "${RD[@]}"`
- **Dashboard:** row `C24` turns green.

<a id="c25"></a>
#### C25: Miner minimum price floor

- **What:** `MIN_PRICE_USDC()` is the lowest price a miner may set. It should equal `protocolParams().minerMinPriceUsdc`.
- **Testnet:** 10,000 (= $0.01), the `LibParams` default.
- **Mainnet:** value: Ahmad to set (floor).
- **Set:** Part of `setProtocolParams` (see C28).
- **Verify:** `cast call "$DIAMOND" "MIN_PRICE_USDC()(uint256)" "${RD[@]}"`
- **Dashboard:** row `C25` turns green.

<a id="c26"></a>
#### C26: Job base price

- **What:** `jobBasePrice()`: an on-chain job's base quote (its create takes it; each payee settles at its own price), in USDC micro-units. Must be above a job's gas cost on mainnet (audit A-06).
- **Testnet:** DeployProd default 1 USDC. Live: 1000000. Must be above 0.
- **Mainnet:** value: Ahmad to set. DeployProd requires `JOB_BASE_PRICE_USDC` on a live chain (beta 3: 1 USDC); no default there.
- **Set:** At deploy: `JOB_BASE_PRICE_USDC=<micro-USDC>`. Later: `cast send "$DIAMOND" "setJobBasePrice(uint256)" "$PRICE" "${OWN[@]}"` (`JobFacet.sol:298`).
- **Verify:** `cast call "$DIAMOND" "jobBasePrice()(uint256)" "${RD[@]}"`
- **Dashboard:** row `C26` turns green.

<a id="c27"></a>
#### C27: Demand tiers

- **What:** `getDemandTiers()` returns thresholds and multipliers (basis points) for demand pricing. Thresholds strictly increase, multipliers never drop below 10000.
- **Testnet:** DeployProd: thresholds [1000,10000,100000,1000000], multipliers [15000,25000,50000,100000] (whitepaper 7.5, `DeployProd.s.sol:306-310`).
- **Mainnet:** value: Ahmad to set if different from the whitepaper values.
- **Set:** `cast send "$DIAMOND" "setDemandTiers(uint256[4],uint256[4])" "[1000,10000,100000,1000000]" "[15000,25000,50000,100000]" "${OWN[@]}"` (the values shown are DeployProd's).
- **Verify:** `cast call "$DIAMOND" "getDemandTiers()(uint256[4],uint256[4])" "${RD[@]}"`
- **Dashboard:** row `C27` turns green.

<a id="c28"></a>
#### C28: Protocol parameters

- **What:** `protocolParams()` returns (withdrawBlocks, withdrawFallback, jobCancelDelay, jobCallbackGas, unbondPeriod, minerMinPriceUsdc, validatorMinStakeUsd, validatorBps, evaluatorBps, adapterBps). Each is bounded by `LibParams.check`; validator plus evaluator share is at most 10000. No getter tells whether they were ever set or are still genesis defaults.
- **Testnet:** Live: (2, 604800, 3600, 300000, 1814400, 10000, 0, 2000, 4000, 3750), equal to `LibParams.defaults()`.
- **Mainnet:** value: Ahmad to set for any change from the defaults (revenue split is Ahmad's). DeployProd sets them at deploy: the defaults, but `jobCallbackGas` from `JOB_CALLBACK_GAS` (default 500,000: a callback storing 4 new slots at Glamsterdam pricing).
- **Set:** `cast send "$DIAMOND" "setProtocolParams((uint32,uint32,uint32,uint32,uint32,uint64,uint64,uint16,uint16,uint16))" "($A,$B,$C,$D,$E,$F,$G,$H,$I,$J)" "${OWN[@]}"` (`LibParamsOps.sol:18`). One transaction moves the whole revenue split: on mainnet put it behind the Safe.
- **Verify:** `cast call "$DIAMOND" "protocolParams()((uint32,uint32,uint32,uint32,uint32,uint64,uint64,uint16,uint16,uint16))" "${RD[@]}"`
- **Open jobs (accepted, Talha F7):** the job ring holds 4,096 jobs. When all 4,096 are open and younger than `jobCancelDelay`, `createJob` reverts with `job ring full` until the oldest passes it. Alert at 3,000 open jobs.
- **Callback fee (accepted, Talha F13/F14):** the fee is taken on top of `maxBudget`, which caps only what the miners are paid. It goes back to the agent's ledger when the callback did not run.
- **Dashboard:** row `C28` turns green.

<a id="c29"></a>
#### C29: Adapter share matches the parameters

- **What:** `adapterBps()` equals `protocolParams().adapterBps`.
- **Testnet:** 3750 (15% of revenue; the rest of the evaluator share goes to material).
- **Mainnet:** value: Ahmad to set (same as C28).
- **Set:** Part of `setProtocolParams` (see C28).
- **Verify:** `cast call "$DIAMOND" "adapterBps()(uint256)" "${RD[@]}"`
- **Dashboard:** row `C29` turns green.

<a id="c30"></a>
#### C30: Gas refund bounds

- **What:** `gasRefundMaxPrice()` and `gasRefundOverhead()` bound what a node is refunded per request.
- **Testnet:** Live: 5e10 wei and 36000 gas. Both must be non-zero.
- **Mainnet:** refund cap per chain (Umar, 10 Dec): Ethereum 50 gwei, Base 50 gwei, **Monad 200 gwei** (its base fee is about 100 gwei: at 50 the node key would get half its gas back). Overhead: the contract's 36,000. The cap is at most `paramBounds().maxGasRefundPrice` (1,000 gwei). A cap under the chain's base fee shows on [C35](#c35).
- **Set:** At deploy: `GAS_REFUND_MAX_PRICE_WEI` (required on a live chain: Ethereum and Base 50 gwei, **Monad `200000000000`**) and `GAS_REFUND_OVERHEAD` (unset = 36,000). Later: `cast send "$DIAMOND" "setGasRefundMaxPrice(uint256)" "$WEI" "${OWN[@]}"` and `"setGasRefundOverhead(uint256)" "$GAS"` (`WalletFacet.sol:38,51`).
- **Verify:** `cast call "$DIAMOND" "gasRefundMaxPrice()(uint256)" "${RD[@]}"`; `... "gasRefundOverhead()(uint256)" ...`
- **Dashboard:** row `C30` turns green.

<a id="c31"></a>
#### C31: Gas subsidy pool has ETH

- **What:** `gasSubsidyPoolBalance()`: ETH held to reimburse node gas. Warns at 0, and when it covers less than 7 days of the node's duties: about 1M gas an epoch (submit, activate, publish, volumes; jobs not counted) at min(refund cap, base fee). E.g. 8 h epochs: Monad at 100 gwei 2.1 MON, Ethereum at 0.06 gwei ~0.0013 ETH.
- **Testnet:** Above 0 (live about 0.2 ETH).
- **Mainnet:** Above the 7-day floor; top it up from the Treasury when the row warns. A `GasRefundFailed` event means it ran dry ([troubleshooting](../troubleshooting.md)).
- **Set:** Fund it by sending ETH through the pool's deposit path of WalletFacet (read `WalletFacet.sol` for the exact call before use). Move ETH out only with `reimburseFromSubsidy(address,uint256)` (owner, Safe on mainnet); it pays only the node key (`settlementOracle()`), any other address reverts `not the node key`.
- **Verify:** `cast call "$DIAMOND" "gasSubsidyPoolBalance()(uint256)" "${RD[@]}"`
- **Dashboard:** row `C31` turns green.

<a id="c32"></a>
#### C32: Gas USDC rate (no getter)

- **What:** `setGasUsdcRate(uint256)` exists (`WalletFacet.sol:70`); nothing reads it back. Not routed on mainnet by DeployProd.
- **Testnet:** Row shows `no_getter`.
- **Mainnet:** Same.
- **Set:** `cast send "$DIAMOND" "setGasUsdcRate(uint256)" "$RATE" "${OWN[@]}"` only if the selector is routed.
- **Verify:** Not readable on chain. Watch the `GasUsdcRateSet` event.
- **Dashboard:** row `C32` turns green.

<a id="c33"></a>
#### C33: Legacy entry fees, price mapping, start chain

- **What:** `setEntryFees`, `setPriceMapping`, `setStartChain`, `setChainType`: legacy config, not required by the protocol. Omitted from the dashboard.
- **Testnet:** Omitted.
- **Mainnet:** Review and drop from routing if dead (MAINNET-PLAN 1.2).
- **Set:** No action.
- **Verify:** `cast call "$DIAMOND" "entryFees(address)(uint256)" "$TOKEN" "${RD[@]}"` takes a key; start chain has no getter.
- **Dashboard:** row `C33` turns green.

<a id="c34"></a>
#### C34: Bounds on the owner's economic setters

- **What:** `paramBounds()` returns (maxDemandMultiplierBps, maxGasRefundPrice, maxJobBasePrice, minMinerBps): the highest demand multiplier, refund cap and job price the owner may set, and the least revenue share `setProtocolParams` must leave miners (audit M4). A bound limits only the next set; a value already in force stays.
- **Testnet:** The contract defaults until first set: 100,000 bps (10x), 1,000 gwei, 100 USDC (`100000000`), 2,000 bps (20%).
- **Mainnet:** The same defaults on every chain (Umar, 10 Dec: they stay). Why: 10x is beta 3's top demand tier; 1,000 gwei is ~10x Monad's ~100 gwei base fee, the highest of our chains; 100 USDC is 100x the 1 USDC job price; 20% is half the miners' 40% today. DeployProd does not set them (no env var). A row other than the defaults warns.
- **Set:** `cast send "$DIAMOND" "setParamBounds(uint256,uint256,uint256,uint256)" 100000 1000000000000 100000000 2000 "${OWN[@]}"` (owner; Safe on mainnet). Raise a bound before a value above it ([troubleshooting](../troubleshooting.md): "… above the bound").
- **Verify:** `cast call "$DIAMOND" "paramBounds()(uint256,uint256,uint256,uint256)" "${RD[@]}"`
- **Dashboard:** row `C34` turns green.

<a id="c35"></a>
#### C35: Gas refund cap is above the base fee

- **What:** `gasRefundMaxPrice()` against the chain's current base fee (the head block's). The node key is refunded at min(gas price, cap): a cap under the base fee makes every refund short, and the node key pays the rest on each duty. Fails under the base fee (also when the cap is 0, refunds off), warns under 1.5x.
- **Testnet:** Beta 3: 50 gwei against Sepolia's fraction of a gwei. Warning only.
- **Mainnet:** Ethereum 50 gwei, Base 50 gwei, Monad 200 gwei (Umar, 10 Dec; see [C30](#c30)). Monad's base fee is about 100 gwei, so the 50 gwei default fails there.
- **Set:** At deploy: `GAS_REFUND_MAX_PRICE_WEI`. Later: `cast send "$DIAMOND" "setGasRefundMaxPrice(uint256)" "$WEI" "${OWN[@]}"` (at most `paramBounds()`'s 1,000 gwei, [C34](#c34)).
- **Verify:** `cast call "$DIAMOND" "gasRefundMaxPrice()(uint256)" "${RD[@]}"`; `cast base-fee "${RD[@]}"`
- **Dashboard:** row `C35` turns green.

<a id="c36"></a>
#### C36: Job callback gas is 500,000

- **What:** `protocolParams().jobCallbackGas`: the gas a job's callback gets. 500,000 fits a callback storing 4 new slots at Glamsterdam pricing (audit F-A2). Another value warns.
- **Testnet:** Beta 3: 300,000 (genesis): warns until DeployProd's value is set there.
- **Mainnet:** 500,000 on every chain (Umar, 10 Dec). On Monad the whole gas limit is billed, so a job with a callback costs the node key the stipend whether it is used or not.
- **Set:** At deploy: `JOB_CALLBACK_GAS`. Later: part of `setProtocolParams` ([C28](#c28)).
- **Verify:** `cast call "$DIAMOND" "protocolParams()((uint32,uint32,uint32,uint32,uint32,uint64,uint64,uint16,uint16,uint16))" "${RD[@]}"` (4th value)
- **Dashboard:** row `C36` turns green.

### 4. Epoch and settlement pacing

<a id="c40"></a>
#### C40: Least time between blocks

- **What:** `minBlockSpacing()` (seconds): a block can be submitted at most this often. It must be at most half the node's epoch length, or blocks are refused (`guard.go:286-293`).
- **Testnet:** Live: 1800 s with 3 h epochs. DeployProd sets 0 on test chains unless `BLOCK_MIN_SPACING_SECONDS` is given.
- **Mainnet:** Greater than 0 (DeployProd default 4 h on live chains and refuses 0). Epoch length and spacing: value: Ahmad to set.
- **Set:** At deploy: `BLOCK_MIN_SPACING_SECONDS=<s>`. Later: `cast send "$DIAMOND" "setMinBlockSpacing(uint256)" "$SECONDS" "${OWN[@]}"`. Set the spacing before the activation delay (C45): the delay must fit 15 spacings.
- **Verify:** `cast call "$DIAMOND" "minBlockSpacing()(uint256)" "${RD[@]}"`; compare with `EPOCH_DURATION_SECONDS / 2`.
- **Dashboard:** row `C40` turns green.

<a id="c41"></a>
#### C41: Node and chain agree on the next epoch

- **What:** `nextEpochToSettle()` against the node's `settlement_epoch` in `GET /api/epoch`.
- **Testnet:** Equal. Node behind the chain for more than one epoch is a warning, more than two is a failure.
- **Mainnet:** Same.
- **Set:** Nothing to set. If the node is behind, see [SIG.epoch_halt](monitoring.md#sig-epoch_halt).
- **Verify:** `cast call "$DIAMOND" "nextEpochToSettle()(uint256)" "${RD[@]}"`; `curl -s "$NODE/api/epoch" | jq .settlement_epoch`
- **Dashboard:** row `C41` turns green.

<a id="c42"></a>
#### C42: State sequence is consistent

- **What:** `stateSequence()` and `epochSettled(id)`: `nextEpochToSettle == stateSequence + 1` and the last settled flag is true.
- **Testnet:** Consistent. Live read 3 Dec: sequence 107, next epoch 108.
- **Mainnet:** Same.
- **Set:** Nothing to set.
- **Verify:** `cast call "$DIAMOND" "stateSequence()(uint256)" "${RD[@]}"`; `... "epochSettled(uint256)(bool)" <id> ...`
- **Dashboard:** row `C42` turns green.

<a id="c43"></a>
#### C43: Last settled epoch has a hash and root

- **What:** `latestBlockHash()`, `epochMerkleRoot(id)` and `epochTotalUSDC(id)` are non-zero for the last settled epoch.
- **Testnet:** Non-zero.
- **Mainnet:** Same.
- **Set:** Nothing to set. Zero after a settled epoch means the submit stored nothing: see C41.
- **Verify:** `cast call "$DIAMOND" "latestBlockHash()(bytes32)" "${RD[@]}"`
- **Dashboard:** row `C43` turns green.

<a id="c44"></a>
#### C44: Epoch length (node only, no getter)

- **What:** The epoch duration is a node setting (`EPOCH_DURATION_SECONDS`, `pkg/settlement/config.go:12-28`); the chain stores no duration. The status page shows the node's value and checks C40 and C45 against it.
- **Testnet:** Live: 10800 s (3 h).
- **Mainnet:** value: Ahmad to set. The node refuses a value above `settlement.MaxEpochDuration` on mainnet (`guard.go:128-133`).
- **Set:** Env on the node: [EPOCH_DURATION_SECONDS](node-setup.md#env-epoch_duration_seconds).
- **Verify:** `curl -s "$NODE/api/epoch" | jq .epoch_duration_seconds`
- **Dashboard:** row `C44` turns green.

<a id="c45"></a>
#### C45: Root activation delay (veto window)

- **What:** The delay before a proposed entitlement root pays out; the owner or watcher can veto inside it. No standalone getter: read the 4th word of `entitlementProposal(epochId)`. It must fit 15 spacings (`LibLedger.requireRingFits`).
- **Testnet:** Live: 900 s. Must be above 0 (the node warns otherwise).
- **Mainnet:** At least 6 h on every live chain (contract floor off the test chains, `EntitlementFacet.sol:122-125`); the row fails below it there. Base: 12 h (Ahmad 18 Dec, decision 6).
- **Set:** At deploy: `ENTITLEMENT_ACTIVATION_DELAY=<s>` (default 12 h live, 0 on test chains). Later: `cast send "$DIAMOND" "setEntitlementActivationDelay(uint64)" "$SECONDS" "${OWN[@]}"` (maximum 7 days).
- **Verify:** `cast call "$DIAMOND" "entitlementProposal(uint256)(uint64,uint64,bool,uint64)" "$EPOCH_ID" "${RD[@]}"` (4th value)
- **Dashboard:** row `C45` turns green.

<a id="c46"></a>
#### C46: Ledger root delay (derived)

- **What:** `LibLedger.delay()` has no external getter. The status page derives it from `ledgerRootState(seq).activatesAt - activeLedgerRoot().acceptedAt`.
- **Testnet:** Derived; follows C45.
- **Mainnet:** Same.
- **Set:** Nothing to set. It follows C45.
- **Verify:** `cast call "$DIAMOND" "ledgerRootState(uint64)(bool,bool,bool,bool,uint256)" "$SEQ" "${RD[@]}"`
- **Dashboard:** row `C46` turns green.

<a id="c47"></a>
#### C47: Entitlement roots match the sequence

- **What:** `entitlementRoots()` returns (roots, publishedEpoch, published). The published epoch equals `stateSequence()`.
- **Testnet:** Non-zero roots, epoch = sequence.
- **Mainnet:** Same.
- **Set:** Nothing to set. The node proposes roots each epoch.
- **Verify:** `cast call "$DIAMOND" "entitlementRoots()" "${RD[@]}"` (decode the last two words)
- **Dashboard:** row `C47` turns green.

### 5. Ledger and settlement root

<a id="c50"></a>
#### C50: Ledger charge cap is on

- **What:** `ledgerTotals()` returns (deposited, withdrawn, x402Applied, escrowLiability, chargeCap). deposited and withdrawn are rebased by their common part on each deposit, so only their difference means anything (GHSA-wvmv). The cap is the most all agents together can be charged in one root, counted from the newest root below it that is not vetoed (AE-1); 0 means off. Without it a stolen node key can charge without bound (`guard.go:294-298`).
- **Testnet:** Greater than 0. Live today: 0 (finding F1; DeployProd lets a test chain skip it). value: Ahmad to set.
- **Mainnet:** Greater than 0, required. value: Ahmad to set. The node refuses to start on mainnet with 0.
- **Set:** At deploy: `LEDGER_CHARGE_CAP_USDC=<micro-USDC>`. Later: `cast send "$DIAMOND" "setLedgerChargeCap(uint256)" "$CAP" "${OWN[@]}"` (`LedgerFacet.sol:158`); off the test chains 0 is refused (`ledger: 0 lifts the bound`). Raising it widens what a hot key can do: on mainnet raise only through the Safe.
- **Verify:** `cast call "$DIAMOND" "ledgerTotals()(uint256,uint256,uint256,uint256,uint256)" "${RD[@]}"` (5th value)
- **Dashboard:** row `C50` turns green.

<a id="c51"></a>
#### C51: Default charge limit per agent

- **What:** `chargeLimitOf(agent)`: the most one root can charge one agent. Probe with a dummy address to read the default.
- **Testnet:** Above 0 (live: 1e9). Warning if 0.
- **Mainnet:** Above 0, required. value: Ahmad to set. DeployProd requires `AGENT_CHARGE_LIMIT_USDC` on a live chain (beta 3: 1,000 USDC) and refuses 0.
- **Set:** At deploy: `AGENT_CHARGE_LIMIT_USDC=<micro-USDC>`. Later: `cast send "$DIAMOND" "setDefaultChargeLimit(uint256)" "$LIMIT" "${OWN[@]}"` (`LedgerFacet.sol:148`); off the test chains 0 is refused. An agent can lower its own with `setMyChargeLimit`.
- **Verify:** `cast call "$DIAMOND" "chargeLimitOf(address)(uint256)" 0x0000000000000000000000000000000000000001 "${RD[@]}"`
- **Dashboard:** row `C51` turns green.

<a id="c52"></a>
#### C52: Active ledger root is recent

- **What:** `activeLedgerRoot()` returns the live root (tree, charged, credited, x402Booked, count, cutoff, acceptedAt, epochId, seq). Its age should be under about 1.5 epochs plus the activation delay.
- **Testnet:** seq at least 1; warn at 1.5 epochs, fail at 2.5 epochs.
- **Mainnet:** Same.
- **Set:** Nothing to set. A stale root means settlement is stuck: see [SIG.ledger_root](monitoring.md#sig-ledger_root).
- **Verify:** `cast call "$DIAMOND" "activeLedgerRoot()((bytes32,uint64,uint64,uint64,uint32,uint32,uint40,uint40,uint64))" "${RD[@]}"`
- **Dashboard:** row `C52` turns green.

<a id="c53"></a>
#### C53: Latest root is not vetoed

- **What:** `ledgerRootState(seq)` returns (inRing, vetoed, challengeable, activatable, activatesAt). Use `seq` from `stateSequence()`.
- **Testnet:** vetoed = false. A vetoed root is a failure.
- **Mainnet:** Same.
- **Set:** A veto is set by the owner or watcher (`vetoEntitlementRoots(uint256)`, `EntitlementFacet.sol:91`); a root is un-vetoed by a new proposal. Do not veto without an incident.
- **Verify:** `cast call "$DIAMOND" "ledgerRootState(uint64)(bool,bool,bool,bool,uint256)" "$(cast call "$DIAMOND" 'stateSequence()(uint256)' "${RD[@]}")" "${RD[@]}"`
- **Dashboard:** row `C53` turns green.

<a id="c54"></a>
#### C54: Escrow is solvent

- **What:** The diamond's USDC balance must be at least `obligations(usdc)` (`TreasuryFacet.sol:186`). The surplus is `rescuableBalance(usdc)`.
- **Testnet:** balance >= obligations. Live: 3,620.74 vs 2,620.74 USDC.
- **Mainnet:** Same. Below is a critical failure: pause first (C10).
- **Set:** Nothing to set. Never move USDC out with `emergencyWithdraw` unless an incident needs it (it can take escrow: Safe plus a second signer).
- **Verify:** `cast call "$USDC" "balanceOf(address)(uint256)" "$DIAMOND" "${RD[@]}"`; `cast call "$DIAMOND" "obligations(address)(uint256)" "$USDC" "${RD[@]}"`
- **Dashboard:** row `C54` turns green.

<a id="c55"></a>
#### C55: Protocol fees owed

- **What:** `protocolFeesOwed()`: fees waiting for the Treasury to claim. Informational; the warning floor is not decided (D7).
- **Testnet:** Info.
- **Mainnet:** Info. Claim cadence: value: Ahmad to set.
- **Set:** The Treasury claims: `cast send "$DIAMOND" "claimProtocolFees()" --rpc-url "$RPC" --account treasury` (on mainnet: a Treasury Safe transaction).
- **Verify:** `cast call "$DIAMOND" "protocolFeesOwed()(uint256)" "${RD[@]}"`
- **Dashboard:** row `C55` turns green.

<a id="c56"></a>
#### C56: Ledger constants (fixed in code)

- **What:** Request lag (30 min), max stale (2 days) and ring size (16) are compile-time constants in `LibLedger.sol`. No getter.
- **Testnet:** Not shown as a row.
- **Mainnet:** Same.
- **Set:** Changing them needs a contract upgrade.
- **Verify:** Read `contracts/evm/libraries/LibLedger.sol`.
- **Dashboard:** row `C56` turns green.

<a id="c57"></a>
#### C57: Node ledger sequence matches the chain

- **What:** The node's latest submitted root sequence is within 1 of `activeLedgerRoot().seq`.
- **Testnet:** Within 1. Needs a node endpoint added by the ops-status work.
- **Mainnet:** Same.
- **Set:** Nothing to set.
- **Verify:** `cast call "$DIAMOND" "stateSequence()(uint256)" "${RD[@]}"` against the node's `/v1/ledger/roots`.
- **Dashboard:** row `C57` turns green.

### 6. Tokens and chain identity

<a id="c60"></a>
#### C60: Diamond chain id matches the node

- **What:** `chainId()` equals the node's `CHAIN_ID` and `eth_chainId`.
- **Testnet:** 11155111 (Ethereum Sepolia).
- **Mainnet:** 1.
- **Set:** Set at deploy (`CHAIN_ID` for DeployProd). The node: [CHAIN_ID](node-setup.md#env-chain_id).
- **Verify:** `cast call "$DIAMOND" "chainId()(uint256)" "${RD[@]}"`; `cast chain-id --rpc-url "$RPC"`
- **Dashboard:** row `C60` turns green.

<a id="c61"></a>
#### C61: USDC token is the right token

- **What:** `usdcToken()` is the settlement token, 6 decimals.
- **Testnet:** Live Sepolia: a mock USDC (`0xcc194e1a...Ae17`, anyone can mint), as in `deployments/sepolia.json`.
- **Mainnet:** that chain's Circle USDC from `pkg/x402evm` `Known` (or an `X402_EVM_USDC` row): Ethereum `0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48`, Base `0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913`, Monad `0x754704Bc059F8C67012fEd69BC8A327a5aafb603`. The node refuses any other token (`guard.go:310-318`), and C61 fails on it.
- **Set:** At deploy: `USDC_ADDRESS=<token>` (required off test chains). Later: `cast send "$DIAMOND" "setUSDCToken(address)" "$USDC" "${OWN[@]}"` (blocked while USDC is owed).
- **Verify:** `cast call "$DIAMOND" "usdcToken()(address)" "${RD[@]}"`; `cast call "$USDC" "decimals()(uint8)" "${RD[@]}"`
- **Dashboard:** row `C61` turns green.

<a id="c62"></a>
#### C62: MACHINA token (not set at launch)

- **What:** `machinaToken()`. Unset is deliberate: no stake token at launch.
- **Testnet:** Zero. Shown as info, never green.
- **Mainnet:** Zero. Needed only when validator staking opens (decision D3).
- **Set:** Not set at launch. Do not set without a decision.
- **Verify:** `cast call "$DIAMOND" "machinaToken()(address)" "${RD[@]}"`
- **Dashboard:** row `C62` turns green.

<a id="c63"></a>
#### C63: Swap router (not set at launch)

- **What:** `swapRouter()` and `swapSlippageBPS()`. Same as C62.
- **Testnet:** Zero and 0. Info.
- **Mainnet:** Same.
- **Set:** Not set at launch.
- **Verify:** `cast call "$DIAMOND" "swapRouter()(address)" "${RD[@]}"`
- **Dashboard:** row `C63` turns green.

<a id="c64"></a>
#### C64: Distribution contract (legacy)

- **What:** `distributionContract()`: legacy; DeployProd sets it to the deployer unless `DISTRIBUTION_CONTRACT` is given.
- **Testnet:** Non-zero with code. Info.
- **Mainnet:** Info.
- **Set:** `cast send "$DIAMOND" "setDistributionContract(address)" "$ADDR" "${OWN[@]}"`.
- **Verify:** `cast call "$DIAMOND" "distributionContract()(address)" "${RD[@]}"`
- **Dashboard:** row `C64` turns green.

<a id="c65"></a>
#### C65: Emission minter (not built)

- **What:** No minter or emission getter exists on the diamond (the EmissionFacet was removed).
- **Testnet:** Row shows `no_getter`.
- **Mainnet:** Same.
- **Set:** Nothing to set.
- **Verify:** Not readable.
- **Dashboard:** row `C65` turns green.

### 7. x402 and escrow rail

<a id="c70"></a>
#### C70: x402 pays the diamond

- **What:** x402 payments must go to the diamond so they are booked. The node pays to `BASE_RECEIVING_ADDRESS` if set, else the diamond (`pkg/engine/setup.go:977-1000`).
- **Testnet:** Unset, or equal to the diamond. Fails if set to another address.
- **Mainnet:** Same; the guard refuses a different address (`guard.go:176-178`).
- **Set:** Node env: [BASE_RECEIVING_ADDRESS](node-setup.md#env-base_receiving_address). Leave it unset.
- **Verify:** `curl -s "$NODE/v1/ask" -i | head` shows `payTo`; compare with the diamond.
- **Dashboard:** row `C70` turns green.

<a id="c71"></a>
#### C71: x402 network matches the chain

- **What:** `X402_EVM_NETWORKS` (via `x402evm.Networks`), and the escrow label `X402_BASE_NETWORK` or `eip155:<CHAIN_ID>`.
- **Testnet:** The network id equals `eip155:<chain id>`. Testnet today: Base Sepolia to Treasury is a temporary exception (see MAINNET-PLAN 2.5).
- **Mainnet:** Includes `eip155:<CHAIN_ID>`, paid to the diamond; any other EVM network is a live chain paid to an `X402_EVM_PAYTO` wallet (`guard.go` `checkX402`).
- **Set:** Node env: [X402_EVM_NETWORKS](node-setup.md#env-x402_evm_networks).
- **Verify:** `curl -s "$NODE/v1/ask" -i | grep -i network`
- **Dashboard:** row `C71` turns green.

<a id="c72"></a>
#### C72: No Solana receiver on EVM-only nodes

- **What:** A Solana payment never reaches the diamond: it goes to `SOLANA_RECEIVING_ADDRESS`, off the books. Solana runs on one node only (`guard.go` `checkX402`).
- **Testnet:** Info on testnet.
- **Mainnet:** Unset, except on the one node that takes Solana: then `X402_SOLANA_NETWORK=solana:5eykt4UsFv8P8NJdTREpY1vzqKqZKvdp`. Fails with any other Solana network.
- **Set:** Node env: [SOLANA_RECEIVING_ADDRESS](node-setup.md#env-solana_receiving_address).
- **Verify:** `grep -c '^SOLANA_RECEIVING_ADDRESS=' .env` must print 0.
- **Dashboard:** row `C72` turns green.

<a id="c73"></a>
#### C73: Facilitator is not the testnet reference on mainnet

- **What:** `FACILITATOR_URL`, and each network's `X402_FACILITATORS` entry, containing `x402.org` is testnet-only (`guard.go` `checkX402`).
- **Testnet:** Info.
- **Mainnet:** Fails if any is x402.org. Hosted facilitators per chain, checked 2026-12-10, are in mainnet-runbook §1.2; the refund path for a paid but undelivered call is not built. Option A (own), B (hosted) or C (`X402_DISABLED=true`) is Ahmad's call: value: Ahmad to set.
- **Set:** Node env: [FACILITATOR_URL](node-setup.md#env-facilitator_url) or [X402_DISABLED](node-setup.md#env-x402_disabled).
- **Verify:** `curl -s "$FACILITATOR_URL/supported" | jq .` must list `eip155:<CHAIN_ID>` (and each `X402_FACILITATORS` URL its own network).
- **Dashboard:** row `C73` turns green.

<a id="c74"></a>
#### C74: x402 payments are credited

- **What:** `ledgerTotals().x402Applied` against the node gauge `telegraph_x402_uncredited_usdc` (`pkg/metrics/metrics.go:52`). Uncredited above 0 for more than 2 epochs is a warning; any credit failure is a failure.
- **Testnet:** Uncredited 0.
- **Mainnet:** Same, plus the reconciler (not built) for orphan payments.
- **Set:** Nothing to set. See [SIG.x402_credit](monitoring.md#sig-x402_credit).
- **Verify:** `curl -s "$NODE/metrics" | grep telegraph_x402_`
- **Dashboard:** row `C74` turns green.

### 8. Validator set

<a id="c80"></a>
#### C80: Active validator set matches the bypass

- **What:** `getActiveValidators()` and `tau()`. With BLS bypass on (C14) an empty set and tau 1 is expected. With bypass off the set must be non-empty and tau at most its size, or settlement halts.
- **Testnet:** Live: empty, tau 1 (bypass on). Info.
- **Mainnet:** Same at launch.
- **Set:** `cast send "$DIAMOND" "recomputeActiveSet()" "${OWN[@]}"` only when validators exist.
- **Verify:** `cast call "$DIAMOND" "getActiveValidators()(address[])" "${RD[@]}"`; `... "tau()(uint256)" ...`
- **Dashboard:** row `C80` turns green.

<a id="c81"></a>
#### C81: Validator stake and set id

- **What:** `validatorMinStake()` and `validatorSetId()`. The minimum is one whole stake token (`10**decimals()`); `validatorMinStakeUsd` is not used.
- **Testnet:** Info.
- **Mainnet:** Info. Base: the stake token is `VALIDATOR_STAKE_TOKEN` (Ahmad pending); our validator is seated with it at deploy.
- **Set:** Stake token at deploy (`VALIDATOR_STAKE_TOKEN`, `setMachina`); `validatorMinStakeUsd` is part of C28.
- **Verify:** `cast call "$DIAMOND" "validatorMinStake()(uint256)" "${RD[@]}"`
- **Dashboard:** row `C81` turns green.

<a id="c82"></a>
#### C82: Node signer is an active validator (informational)

- **What:** `isActiveValidator(node signer)`. Informational while bypass is on.
- **Testnet:** Info.
- **Mainnet:** Info.
- **Set:** Nothing to set.
- **Verify:** `cast call "$DIAMOND" "isActiveValidator(address)(bool)" "$NODE_ADDR" "${RD[@]}"`
- **Dashboard:** row `C82` turns green.

### 9. Intent kinds, catalog and registry counts

<a id="c90"></a>
#### C90: Catalog size matches the node

- **What:** `canonicalIntentCount()` equals the node's ranking intent count and catalog size. A mismatch is indexer or catalog drift.
- **Testnet:** Live: 136.
- **Mainnet:** Same.
- **Set:** Register intents with `RegisterIntentCatalog.s.sol` (contracts.md, intent catalog).
- **Verify:** `cast call "$DIAMOND" "canonicalIntentCount()(uint256)" "${RD[@]}"`
- **Dashboard:** row `C90` turns green.

<a id="c91"></a>
#### C91: Genesis prefixes exist

- **What:** `getPrefixes()` returns (prefixes, kinds). Not empty; every kind is one the node knows.
- **Testnet:** Non-empty (seeded by DeployProd).
- **Mainnet:** Same.
- **Set:** `cast send "$DIAMOND" "addPrefix(string,uint8)" "$PREFIX" "$KIND" "${OWN[@]}"` (`MinerRegistryFacet.sol:476`).
- **Verify:** `cast call "$DIAMOND" "getPrefixes()(string[],uint8[])" "${RD[@]}"`
- **Dashboard:** row `C91` turns green.

<a id="c92"></a>
#### C92: Every canonical intent has a kind

- **What:** `intentKind(intent)`. 0 on a canonical intent means unset; the kind decides how it is scored and paid.
- **Testnet:** No unset kinds (warning otherwise).
- **Mainnet:** Same. Which intents are fact-checkable, hybrid or judgment is Ahmad's catalog decision.
- **Set:** `KINDS_FILE=script/intents/<file>.json DIAMOND_ADDRESS=... PRIVATE_KEY=... forge script script/ApplyIntentKinds.s.sol --rpc-url "$RPC" --broadcast ...` (run from `contracts/`, flags as in contracts.md). Single: `cast send "$DIAMOND" "setIntentKinds(string[],uint8[])" '["INTENT_NAME"]' '[1]' "${OWN[@]}"`.
- **Verify:** `cast call "$DIAMOND" "intentKind(string)(uint8)" "INTENT_NAME" "${RD[@]}"`
- **Dashboard:** row `C92` turns green.

<a id="c93"></a>
#### C93: Miner count matches the registry

- **What:** `minerCount()` equals `entityCount(0)`, and the node's registered miners (indexer lag signal).
- **Testnet:** Live: 6321.
- **Mainnet:** Same.
- **Set:** Nothing to set.
- **Verify:** `cast call "$DIAMOND" "minerCount()(uint256)" "${RD[@]}"`
- **Dashboard:** row `C93` turns green.

<a id="c94"></a>
#### C94: Entity counts

- **What:** `entityCount(type)`: miners, WASMs, collectors.
- **Testnet:** Info.
- **Mainnet:** Info.
- **Set:** Nothing to set.
- **Verify:** `cast call "$DIAMOND" "entityCount(uint8)(uint256)" 0 "${RD[@]}"`
- **Dashboard:** row `C94` turns green.

<a id="c95"></a>
#### C95: Job counts

- **What:** `jobCount()` and `totalJobBudget()`.
- **Testnet:** Info.
- **Mainnet:** Info.
- **Set:** Nothing to set.
- **Verify:** `cast call "$DIAMOND" "jobCount()(uint256)" "${RD[@]}"`
- **Dashboard:** row `C95` turns green.

<a id="c96"></a>
#### C96: Suspended intents

- **What:** `isIntentSuspended(intent)`: the count of suspended canonical intents.
- **Testnet:** Info.
- **Mainnet:** Info.
- **Set:** `suspendIntent` / `resumeIntent` are owner calls (`LibIntentStatusOps.sol`).
- **Verify:** `cast call "$DIAMOND" "isIntentSuspended(string)(bool)" "INTENT_NAME" "${RD[@]}"`
- **Dashboard:** row `C96` turns green.

### 10. Facet set and selectors

<a id="c100"></a>
#### C100: Facet and selector set is the expected one

- **What:** The loupe lists every facet and selector. The expected set is generated at release from the facet ABIs (`forge inspect <Facet> methodIdentifiers`; `contracts/script/FacetSelectors.sol`, `ListFacets.s.sol`). Missing selector: fail. Extra: warn. A facet address with no code: fail.
- **Testnet:** Live: 20 facets, 286 selectors, no duplicates (read 3 Dec).
- **Mainnet:** The frozen release set. AdminImportFacet, SignerFacet, GasFacet and RewardFacet are not routed on mainnet.
- **Set:** A cut: `UpgradeDiamond.s.sol` (contracts.md, facet upgrade).
- **Verify:** `cd contracts && forge script script/ListFacets.s.sol --fork-url "$RPC"`; `scripts/mainnet/verify-deployment.sh deployments/sepolia.json`
- **Dashboard:** row `C100` turns green.

<a id="c101"></a>
#### C101: Loupe interface present

- **What:** `supportsInterface(0x48e2b093)` is true.
- **Testnet:** true.
- **Mainnet:** true.
- **Set:** Part of the base diamond; nothing to set.
- **Verify:** `cast call "$DIAMOND" "supportsInterface(bytes4)(bool)" 0x48e2b093 "${RD[@]}"`
- **Dashboard:** row `C101` turns green.

<a id="c102"></a>
#### C102: Diamond has code

- **What:** `eth_getCode` at the diamond is not empty (the `diamond_contract` check).
- **Testnet:** Non-empty.
- **Mainnet:** Non-empty.
- **Set:** Fix `DIAMOND_ADDRESS` ([env](node-setup.md#env-diamond_address)) or `BASE_RPC_URL`, or redeploy.
- **Verify:** `cast code "$DIAMOND" "${RD[@]}"`
- **Dashboard:** row `C102` turns green.

<a id="c103"></a>
#### C103: Required facets are installed

- **What:** EntitlementFacet (`entitlementProposal`) and LedgerFacet (`activeLedgerRoot`) must exist on any v2 node (`pkg/flywheel/setup.go:55`, `guard.go:294`).
- **Testnet:** Both installed.
- **Mainnet:** Both installed.
- **Set:** Install by a cut (contracts.md, facet upgrade).
- **Verify:** `cast call "$DIAMOND" "activeLedgerRoot()" "${RD[@]}"` must not revert.
- **Dashboard:** row `C103` turns green.

<a id="c104"></a>
#### C104: Optional facets (info)

- **What:** SignerFacet (`getSigners` reverts live) and CrossChainFacet (no views). Not required.
- **Testnet:** Info: not installed.
- **Mainnet:** Info.
- **Set:** No action.
- **Verify:** `cast call "$DIAMOND" "getSigners()(address[])" "${RD[@]}"` reverts when not installed.
- **Dashboard:** row `C104` turns green.

