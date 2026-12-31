# Mainnet playbook: deploy, start a node, recover

The one page to deploy Telegraph on a live chain (Ethereum, Base or Monad), start
its node and watcher, and fix what goes wrong at bootstrap. One diamond, one node,
one Clef server and one watcher per chain; no bridge. Do the whole page once per
chain. Every step has one command, what you should see, and what to do if not.

Rules:
- Every deploy, owner transaction, restart or env change on a live chain needs Umar's OK.
- Never put a key in a command, a file in the repo, chat or a log. Commands below read
  keys from a hidden prompt or a mode-600 file.
- Run the whole page on a local fork first ([section 8](#8-rehearse-on-a-fork)). It was
  rehearsed that way on Base and Monad forks on 15 Dec 2026.
- Reference pages, for detail: [contracts.md](contracts.md) (every chain setting),
  [node-setup.md](node-setup.md) (every env variable), [maintenance.md](maintenance.md),
  [monitoring.md](monitoring.md), [../mainnet-runbook.md](../mainnet-runbook.md).

## 1. Who holds which key

| Key | Who holds it, where | What it can do | If it leaks | How to rotate |
|---|---|---|---|---|
| **Deployer** | the admin machine, Foundry keystore `deployer-<net>`; a fresh key that never touched a testnet | Deploys. Is the diamond's owner until the Safe accepts (step D11). After that: nothing (it is only the legacy `distributionContract` field, which no money path reads) | **Before the handover:** the attacker can make itself owner. The diamond is lost: do not hand over, deploy a new one with a new deployer (no user money is in it yet). **After:** no power. Move its leftover ETH out | Not rotated: retired after D11 |
| **Owner Safe** | a Safe on this chain, threshold 2 or more; signers are not the node operator | Everything: `diamondCut` (any code), pause, every setter, vetoes, oracles, guardian, Treasury, rescue | Total loss if the threshold is reached: an upgrade can take every USDC | Replace a signer in the Safe UI (Settings, Owners). Whole Safe: `transferOwnership(<new Safe>)`, then the new Safe calls `acceptOwnership()` |
| **Treasury Safe** | a second Safe on this chain | Receives the validator's share and protocol fees (`claimProtocolFees`). Cannot change the diamond | Future fees go to the attacker | Owner Safe: `setTreasury(<new Safe>)` |
| **Node key** | inside Clef on its own server (`scripts/mainnet/clef/setup-server.sh`); never on the node | Settlement oracle and volume oracle: submits roots, activates them, credits x402, signs delivery logs, resolves jobs | Can propose bad roots, bounded by the charge cap and limit, stopped by the watcher and the veto window | Pause, veto, `setup-server.sh rotate`, then `setSettlementOracle` + `setVolumeOracle` from the owner Safe (table 6, "node key leaked") |
| **Guardian (watcher key)** | `/opt/ledgerwatch/env` (mode 600) on the watcher host, its own cloud account | Challenges a bad root, `guardianHalt()` (vetoes pending roots and pauses). Nothing else | Can pause the diamond and veto roots (an outage, no theft) | Owner Safe: `setLedgerGuardian(<new address>)`, new key in `/opt/ledgerwatch/env`, restart the watcher |
| **Facilitator** | a hosted service (open question: which one per chain). `scripts/mainnet/x402-facilitator` is for fork tests only: never run it on a live chain | Settles x402 payments; the payer's signature names the diamond as `payTo`, so it cannot redirect funds | A hosted one has no key of ours. An API key (`PAYAI_API_KEY_*`) leak: rate abuse only | New API key in the node `.env`, restart |
| **Clef passwords and master seed** | the Clef server, backed up offline with the keystore | Unlock the node key | Same as the node key | `setup-server.sh rotate` |
| **libp2p key, `INTERNAL_SECRET`, `OPS_TOKEN`, DB password** | node `.env` and `P2P_KEY_PATH`, mode 600 | Node identity; `/internal/*` routes; the ops page; the database | Someone can call the node's internal routes or read its DB | New value in `.env`, restart the node |

No BLS bypass (decision 2): the validator manager key (offline; it registered the validator once, with one whole stake token) and the BLS key (`BLS_PRIVATE_KEY`, on the node, apart from the operator key) are kept. Validator registration stays closed.

## 2. Values to collect, per chain

Fill this before you start. Addresses only; no keys.

| Value | Ethereum | Base | Monad | Who decides |
|---|---|---|---|---|
| `CHAIN_ID` | `1` | `8453` | `143` | fixed |
| `RPC` (primary, a paid provider; plus a backup from another provider) | FILL | FILL | FILL | Umar |
| `USDC_ADDRESS` (Circle's) | `0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48` | `0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913` | `0x754704Bc059F8C67012fEd69BC8A327a5aafb603` | fixed |
| x402 network | `eip155:1` | `eip155:8453` | `eip155:143` | fixed |
| Facilitator URL (must list the network in `GET /supported`) | `https://facilitator.ultravioletadao.xyz`, after one small real payment test | PayAI or Coinbase CDP | FILL | Umar, 16 Dec; candidates in [runbook §1.2](../mainnet-runbook.md) |
| `OWNER_SAFE`, `TREASURY` (two different Safes) | FILL | FILL | FILL | Umar (owner-tier plan) |
| `SETTLEMENT_ORACLE` (node key, from step K1) | from K1 | from K1 | from K1 | made in K1 |
| `LEDGER_GUARDIAN` (watcher key, from step K2) | from K2 | from K2 | from K2 | made in K2 |
| `DEPLOYER` (fresh key, from step K3) | from K3 | from K3 | from K3 | made in K3 |
| Clef `MAX_FEE_GWEI` | `500` | `500` | `500` | runbook §1.1 default |
| `GAS_REFUND_MAX_PRICE_WEI` | `50000000000` | `50000000000` | `200000000000` | Umar, 10 Dec |
| Node `BLOCK_RANGE_SIZE` | unset (10) | `30` | `100` | RPC log limits |
| `JOB_BASE_PRICE_USDC`, `AGENT_CHARGE_LIMIT_USDC`, `LEDGER_CHARGE_CAP_USDC` | **Ahmad decides** | **Ahmad decides** | **Ahmad decides** | required: DeployProd refuses a live chain without them |
| `EPOCH_DURATION_SECONDS` (node), `BLOCK_MIN_SPACING_SECONDS` (at most half of it), `ENTITLEMENT_ACTIVATION_DELAY` (at least 21600, at most 15 x spacing) | **Ahmad decides** | **Ahmad decides** | **Ahmad decides** | unset = 8 h epoch, 4 h spacing, 6 h delay |
| Bonds, demand tiers, protocol params | **Ahmad decides** | **Ahmad decides** | **Ahmad decides** | unset = the defaults in [contracts.md](contracts.md#per-chain-deploy-values-deployprod-env) |
| `SETTLE_MAX_BASEFEE_GWEI` (0 = off) and `SETTLE_GAS_DEADLINE_SECONDS` (default 7200): optional cheap-gas wait for settlement sends | `1` and unset (2 h) | unset | unset | Umar, 16 Dec |
| Gas Subsidy Pool funding (ETH / MON) and node key gas | FILL | FILL | FILL | Umar |
| Public bucket for leaf files (`LEDGER_PUBLIC_URL`); dashboard alert channel | FILL | FILL | FILL | Umar |

## 3. Keys first (before the deploy)

**K1. Clef server: the node key.** On the Clef server, from a repo checkout at the release commit:
```bash
sudo CHAIN_ID=<chain id> MAX_FEE_GWEI=500 scripts/mainnet/clef/setup-server.sh init 0x0000000000000000000000000000000000000001 <clef private ip>
```
- You see: `✓ node key 0x…`, `✓ Clef serving on http://<ip>:8550`, `✓ Clef signs for 0x…`, then the two
  `.env` lines `VALIDATOR_SIGNER_URL=…` and `VALIDATOR_ADDRESS=0x…`. That address is `SETTLEMENT_ORACLE`.
- The diamond address is a placeholder now; step N1 sets the real one.
- Then back up `/var/lib/telegraph-clef/{keystore,config/masterseed.json,secret}` offline, together.
- Firewall: only the node may reach port 8550.
- If not: it names the failing step. `needs expect`: `apt install expect`. `already set up`: use `rules`, not `init`.

**K2. Watcher host: the guardian key.** On the watcher host (its own cloud account):
```bash
sudo useradd -r ledgerwatch 2>/dev/null; sudo install -d -m 700 -o ledgerwatch /opt/ledgerwatch
cast wallet new --json | jq -r '.data[0] | "# guardian \(.address)\nLEDGER_WATCH_KEY=\(.private_key)"' | sudo install -m 600 -o ledgerwatch /dev/stdin /opt/ledgerwatch/env
sudo head -1 /opt/ledgerwatch/env
```
- You see: `# guardian 0x…`. That address is `LEDGER_GUARDIAN`. The key never prints.
- Fund that address with a little ETH (MON on Monad): it pays for challenges.

**K3. Admin machine: the deployer key.**
```bash
cast wallet new ~/.foundry/keystores deployer-<net>
```
- It asks for a password and prints `Address: 0x…`. That is `DEPLOYER`. Fund it with the
  deploy gas the fork rehearsal measured (section 8) plus half again.

**K4. Safes.** Create the owner Safe and the Treasury Safe on this chain in the Safe UI,
threshold 2 or more, signers who do not run the node.

## 4. Deploy (admin machine)

**D1. Code and build.**
```bash
git clone git@github.com:telegraphprotocol/Telegraph.git && cd Telegraph && git checkout <release commit>
git submodule update --init contracts/lib/forge-std contracts/lib/openzeppelin-contracts
(cd contracts && forge build --skip test) && scripts/ops/preflight.sh
```
- You see: `preflight: 0 fail`. If not: install what it names.
- Run every later command from this folder, on this one build.

**D2. The deploy values.** One file per chain, outside the repo:
```bash
mkdir -p ~/tg-<net> && cat > ~/tg-<net>/deploy.env <<'EOF'
NET=FILL
CHAIN_ID=FILL
RPC=FILL
USDC_ADDRESS=FILL
DEPLOYER=FILL
OWNER_SAFE=FILL
TREASURY=FILL
SETTLEMENT_ORACLE=FILL
LEDGER_GUARDIAN=FILL
# No BLS bypass on a live chain (decision 2): the validator is seated instead.
VALIDATOR_STAKE_TOKEN=FILL
VALIDATOR_MANAGER=FILL
# Ahmad decides these four (a live chain refuses to deploy without them; decision 7 values are provisional).
JOB_BASE_PRICE_USDC=FILL
AGENT_CHARGE_LIMIT_USDC=FILL
LEDGER_CHARGE_CAP_USDC=FILL
GAS_REFUND_MAX_PRICE_WEI=FILL
# Leave a line out to take the default in contracts.md (12 h epoch: 21600, 43200; Ahmad 18 Dec).
#BLOCK_MIN_SPACING_SECONDS=
#ENTITLEMENT_ACTIVATION_DELAY=
EOF
chmod 600 ~/tg-<net>/deploy.env
```
Edit every `FILL` (section 2), then check:
```bash
grep -n FILL ~/tg-<net>/deploy.env || echo "no FILL left"
```

**D3. Load it and check the chain, the token and the roles.**
```bash
set -a; . ~/tg-<net>/deploy.env; set +a; scripts/mainnet/deploy-check.sh
```
- You see: `chain ok`, `USDC ok`, both Safes with their threshold and owners, `roles ok`, `deployer balance`.
- If `WRONG CHAIN`: the RPC is another chain. Fix `RPC` and load again. Never deploy on it.
- If `USDC is not Circle's`: fix `USDC_ADDRESS` from section 2. DeployProd only checks it is a
  6-decimal token, so a wrong token would deploy.
- If a role line fails: two roles share a key, or a Safe has threshold 1. Fix before going on.

**D4. Deploy.**
```bash
export PRIVATE_KEY=$(cast wallet decrypt-keystore deployer-$NET | awk '{print $NF}')
cd contracts && forge script script/DeployProd.s.sol:DeployProd --rpc-url "$RPC" --broadcast --slow \
  --skip-simulation --gas-estimate-multiplier 110 --skip test 2>&1 | tee -a ~/tg-$NET/deploy.log; cd ..
```
- You see, at the end: `Diamond:         0x…` and `ONCHAIN EXECUTION COMPLETE & SUCCESSFUL`.
- If it refuses before sending (`live chain: set …`, `must not be the admin`): a value is
  missing or two roles are the same key. Nothing was sent. Fix `deploy.env`, load it, run D4 again.
- If it stops partway (RPC error, you pressed Ctrl-C, the machine died): run the **same
  command with `--resume`** added. It sends only what is left. **Never run D4 again without
  `--resume`** after anything was sent: that deploys a second diamond.

**D5. Record the diamond and its block.**
```bash
DIAMOND=$(grep -oE 'Diamond: +0x[0-9a-fA-F]{40}' ~/tg-$NET/deploy.log | tail -1 | awk '{print $2}')
DEPLOY_BLOCK=$(jq -r '[.receipts[].blockNumber] | min' contracts/broadcast/DeployProd.s.sol/$CHAIN_ID/run-latest.json | cast to-dec)
printf 'DIAMOND=%s\nDEPLOY_BLOCK=%s\n' "$DIAMOND" "$DEPLOY_BLOCK" | tee -a ~/tg-$NET/deploy.env
cast call "$DIAMOND" 'owner()(address)' --rpc-url "$RPC"
```
- You see the diamond, its deploy block, and `owner()` = `DEPLOYER`.

**D6. Intent catalog** (until it runs every miner registration reverts):
```bash
cd contracts && for f in general deterministic fx_now judgment security weather_check; do
  DIAMOND_ADDRESS=$DIAMOND INTENTS_FILE=script/intents/$f.json forge script script/RegisterIntentCatalog.s.sol:RegisterIntentCatalog \
    --rpc-url "$RPC" --broadcast --slow --skip-simulation --gas-estimate-multiplier 110 --skip test || break
done; cd ..
```
- You see each file end `ONCHAIN EXECUTION COMPLETE & SUCCESSFUL`. If one stops: run the loop
  again from that file. A rerun skips intents already registered.

**D7. The record and the first check.**
```bash
jq -n --arg net $NET --argjson id $CHAIN_ID --arg c $(git rev-parse HEAD) --arg d $DIAMOND --argjson b $DEPLOY_BLOCK \
  --arg u $USDC_ADDRESS --arg o $DEPLOYER --arg t $TREASURY --arg s $SETTLEMENT_ORACLE --arg g $LEDGER_GUARDIAN \
  '{network:$net, chainId:$id, rpc:"<public RPC>", commit:$c, diamond:$d, deployBlock:$b, usdc:$u, owner:$o,
    treasury:$t, settlementOracle:$s, volumeOracle:$s, ledgerGuardian:$g}' > deployments/$NET.json
scripts/mainnet/verify-deployment.sh deployments/$NET.json "$RPC"
```
- You see `ok` on every line except two: `owner is a contract (the Safe)` and `owner Safe
  threshold` FAIL until the handover (D11). Anything else FAIL: stop, read the line, fix it now
  while the deployer is still the owner ([contracts.md](contracts.md) has every setting).

**D8. Guardian check.**
```bash
cast call "$DIAMOND" 'ledgerGuardian()(address)' --rpc-url "$RPC"
```
- You see `LEDGER_GUARDIAN`. If not: `cast send "$DIAMOND" 'setLedgerGuardian(address)' $LEDGER_GUARDIAN --account deployer-$NET --rpc-url "$RPC"` now (after D11 it is a Safe transaction).

**D9. Gas Subsidy Pool.** It pays the node key back for settlement gas. From any wallet (the Treasury Safe in its UI, or):
```bash
cast send "$DIAMOND" 'fundGasSubsidyPool()' --value <amount>ether --account <funder> --rpc-url "$RPC"
cast call "$DIAMOND" 'gasSubsidyPoolBalance()(uint256)' --rpc-url "$RPC"
```
- You see the pool balance in wei. Also send the node key (`SETTLEMENT_ORACLE`) some ETH: it pays first
  and is refunded in the same transaction. An empty pool does not stop settlement: the node key just pays.

**D10. Owner steps of this release, while the deployer is owner.** Read the release PR's
"Deployment and compatibility" section (older PRs: the prdoc "Rollout" section) and send each owner call it lists now. Most releases list none.

**D11. Hand the owner to the Safe.**
```bash
cast send "$DIAMOND" 'transferOwnership(address)' $OWNER_SAFE --account deployer-$NET --rpc-url "$RPC"
cast call "$DIAMOND" 'pendingOwner()(address)' --rpc-url "$RPC"
```
- You see `pendingOwner()` = `OWNER_SAFE`. The deployer is still the owner until the Safe accepts.
- Then in the Safe UI: New transaction, Transaction Builder, address `$DIAMOND`, "custom data"
  `0x79ba5097` (`cast calldata 'acceptOwnership()'`), value 0. Sign with the threshold, execute.
- Confirm:
```bash
cast call "$DIAMOND" 'owner()(address)' --rpc-url "$RPC"; cast call "$DIAMOND" 'pendingOwner()(address)' --rpc-url "$RPC"
cast call "$DIAMOND" 'pause()' --from $DEPLOYER --rpc-url "$RPC"
```
- You see `owner()` = `OWNER_SAFE`, `pendingOwner()` = `0x0000…0000`, and the last call reverts `not the owner`.
- If the Safe cannot accept (wrong address, a Safe on another chain): the deployer is still owner.
  Cancel with `transferOwnership(0x0000000000000000000000000000000000000000)` and start D11 again with the right Safe.

**D12. Retire the deployer and verify again.**
```bash
unset PRIVATE_KEY
jq --arg o $OWNER_SAFE '.owner = $o' deployments/$NET.json > /tmp/rec.json && mv /tmp/rec.json deployments/$NET.json
scripts/mainnet/verify-deployment.sh deployments/$NET.json "$RPC"
```
- You see `deployment verified`. Move the deployer's leftover ETH to the Treasury.
  Commit `deployments/<net>.json` with the release.

## 5. Start the node (node server) and the watcher

**N1. Clef rules for this diamond** (Clef server):
```bash
sudo scripts/mainnet/clef/setup-server.sh rules <diamond> <clef private ip>
```
- You see `✓ rules for node 0x… on diamond 0x…, chain <id>` and `✓ Clef serving`.

**N2. Binary.**
```bash
mkdir -p ~/tg-node && go build -trimpath -o ~/tg-node/telegraph-$(git rev-parse --short=8 HEAD) . \
  && ln -sfn telegraph-$(git rev-parse --short=8 HEAD) ~/tg-node/telegraph
```

**N3. Database.**
```bash
sudo -u postgres createuser --pwprompt telegraph; sudo -u postgres createdb -O telegraph telegraph
```

**N4. Node env.** Write it, then edit every `FILL`:
```bash
install -m 600 /dev/null ~/tg-node/.env && cat > ~/tg-node/.env <<'EOF'
ID=FILL
MONIKER=FILL
KEY=placeholder-not-a-secret
PARTY_PASSWORD=placeholder
IP=http://FILL:7044
PORT=7044
IS_GENESIS=true
FINISHED_SETUP=true
AUTO_REGISTER_ALL_NETWORKS=false
LOG_LEVEL=1
TELEGRAPH_NETWORK=mainnet
CHAIN_ID=FILL
CHAIN_TYPE=EVM
NAME=FILL
CONTRACT_ADDRESS=FILL
DIAMOND_ADDRESS=FILL
EVM_HTTP_URL=FILL
BASE_RPC_URL=FILL
# the deploy block (DEPLOY_BLOCK); read once, on the first start
CHAIN_SYNC_BLOCK=FILL
# Base 30, Monad 100, Ethereum: leave it out
#BLOCK_RANGE_SIZE=
# the two lines Clef printed in K1
VALIDATOR_SIGNER_URL=FILL
VALIDATOR_ADDRESS=FILL
POSTGRES_DSN=postgres://telegraph:FILL@127.0.0.1:5432/telegraph?sslmode=disable
# openssl rand -hex 32
INTERNAL_SECRET=FILL
P2P_PORT=4001
P2P_KEY_PATH=FILL
OPS_LISTEN_ADDR=127.0.0.1:7149
# Ahmad decides; at least twice the diamond's block spacing
EPOCH_DURATION_SECONDS=FILL
LEDGER_PUBLISH_DIR=FILL
LEDGER_PUBLIC_URL=FILL
DELIVERY_JOURNAL_PATH=data/delivery-journal.jsonl
FACILITATOR_URL=FILL
X402_EVM_NETWORKS=eip155:FILL
# team wallets that pay for tests or bootstrap traffic, address:class
#TELEGRAPH_PROTOCOL_FUNDED_WALLETS=
# Ethereum only (Umar, 16 Dec); put the same line in /opt/ledgerwatch/env
#SETTLE_MAX_BASEFEE_GWEI=1
OPENAI_API_URL=FILL
OPENAI_API_KEY=FILL
OPENAI_API_MODEL=FILL
ROUTER_CONTEXT_PATH=FILL
SUBNET_ENABLED=true
EOF
```
- Models, parser and scoring assets: [node-setup.md](node-setup.md#environment-variables).
  No `VALIDATOR_KEY`, `OPERATOR_KEY` or `PRIVATE_KEY`: the node refuses them on mainnet.
- Sync `LEDGER_PUBLISH_DIR` to the public bucket every minute (cron); `LEDGER_PUBLIC_URL` is that bucket.

**N5. Schema, migrations and the network row** (before the first start):
```bash
scripts/ops/db-init.sh --env ~/tg-node/.env
```
- You see `applied schema.sql`, each migration, `network row: chain <id> -> <diamond>`, `done`.
- If it stops on a migration: fix the cause it prints, run it again. It is safe to rerun.

**N6. Facilitator.**
```bash
curl -s <facilitator url>/supported | jq -c '[.kinds[] | {scheme, network}]'
```
- You see `{"scheme":"exact","network":"eip155:<chain id>"}` in the list. If not, that
  facilitator cannot take this chain's payments: pick another, or set `X402_DISABLED=true`
  (escrow and WebSocket still take payments).

**N7. Preflight.**
```bash
scripts/ops/preflight.sh --env ~/tg-node/.env --workdir ~/tg-node
```
- You see `preflight: 0 fail`. Each FAIL names the variable or the chain value to fix;
  `mainnet refuses` means the node would not start.

**N8. Start.** Copy `scripts/ops/telegraph-node.service` to `/etc/systemd/system/telegraph.service`, set
`USER` and the paths to `~/tg-node`, then:
```bash
sudo systemctl daemon-reload && sudo systemctl enable --now telegraph
until curl -sf localhost:7044/livez >/dev/null; do sleep 5; done; scripts/ops/health.sh http://127.0.0.1:7044 --unit telegraph --log ~/tg-node/node.log
```
- You see the API up in about 90 s. The listener then reads the chain from `CHAIN_SYNC_BLOCK` at `BLOCK_RANGE_SIZE` blocks per 6 s poll: a deploy a day old takes minutes before a miner shows up. `/readyz` stays 503 (`epoch_settlement`, `active_miners`, `chain_rpc` while it is behind) until
  the first epoch closes and a miner is active: expected.
- If the node exits at once: `grep -m1 'mainnet' ~/tg-node/node.log` names every problem (the
  mainnet guard). Fix them and start again.
- Chain rows: `curl -s localhost:7149/ops/status.json | jq '.rows[] | select(.status=="fail")'` (none should fail
  but the first-epoch ones).

**N9. Watcher** (watcher host). Append to the env file from K2, then start it:
```bash
sudo tee -a /opt/ledgerwatch/env > /dev/null <<'EOF'
LEDGER_WATCH_RPC=FILL
LEDGER_WATCH_DIAMOND=FILL
LEDGER_WATCH_SOURCES=<LEDGER_PUBLIC_URL>/leaves,http://<node>:7044/v1/ledger/leaves
LEDGER_WATCH_EVIDENCE_SOURCES=<LEDGER_PUBLIC_URL>/evidence,http://<node>:7044/v1/ledger/evidence
LEDGER_WATCH_STATUS_ADDR=127.0.0.1:7150
LEDGER_WATCH_POLL=30s
EOF
go build -o /tmp/ledgerwatch ./cmd/ledgerwatch && sudo install -o ledgerwatch /tmp/ledgerwatch /opt/ledgerwatch/
sudo cp scripts/mainnet/ledger-watch.service /etc/systemd/system/telegraph-ledger-watch.service
sudo systemctl daemon-reload && sudo systemctl enable --now telegraph-ledger-watch
sudo journalctl -u telegraph-ledger-watch -n 5
```
- You see `sending as 0x… (must be the diamond's ledger guardian)` with the `LEDGER_GUARDIAN` address, then `watching`.
- Alerts: the internal dashboard reads the watcher's `/status.json` (`LEDGER_WATCH_STATUS_ADDR`, default
  127.0.0.1:7150) and the node's `/ops/status.json`, and posts to Discord. `LEDGER_WATCH_WEBHOOK` is optional.
- If you set `SETTLE_MAX_BASEFEE_GWEI` / `SETTLE_GAS_DEADLINE_SECONDS` for the node, put the same two lines in /opt/ledgerwatch/env.
- The alert `this watcher sends as … but the diamond's ledger guardian is …`: the diamond's guardian is another key. Owner Safe:
  `setLedgerGuardian(<this address>)`.

**N10. First paid request.** A root is built only for an epoch with paid traffic. Once a miner is
active (`curl -s localhost:7044/api/miners | jq length`), pay one ask from a team wallet
(list it in `TELEGRAPH_PROTOCOL_FUNDED_WALLETS` so it does not count as real demand):
```bash
read -rsp 'payer key: ' X402_PAYER_KEY; echo; export X402_PAYER_KEY
go run ./scripts/mainnet/x402-ask -network eip155:$CHAIN_ID -url http://127.0.0.1:7044/engine/v1/ask/<miner id> -body '<ask body>'
```
- You see a receipt with `rail` x402 and its amount. If the payment fails: table 6, facilitator rows.

**N11. First epoch and its root.** One `EPOCH_DURATION_SECONDS` after the start the epoch closes; the node
builds the root, holds it 1 h, then sends it; it activates after `ENTITLEMENT_ACTIVATION_DELAY`.
```bash
grep -E 'root held|on-chain submit succeeded' ~/tg-node/node.log | tail -3
curl -s localhost:7044/v1/ledger/roots | jq -c '.[] | {seq, epoch_id, status}'
cast call "$DIAMOND" 'stateSequence()(uint256)' --rpc-url "$RPC"
```
- You see `root held … sends at <time>`, then `on-chain submit succeeded`; the root goes
  `built` → `accepted` (on chain) → `active` (the keeper activates it within 15 s of its due time);
  `stateSequence()` goes up by one each epoch.
- The root went through when `/v1/ledger/roots` says `active` and `activeLedgerRoot()` on chain has that `seq`.
- If it stays `built` past `sends at`: table 6, "root not sent". If `accepted` stays an hour past its due time
  (the watcher alerts `not activated N min after it was due`): table 6.

**N12. Backups, then monitoring.** Section 6, then [monitoring.md](monitoring.md) and the cron jobs in
[runbook §3](../mainnet-runbook.md): `audit.sh deployments/<net>.json` every 15 min (it FAILs on the D11 owner events until you review them and set `ADMIN_ACK_BLOCK` to the current block), `reconcile.py` after each epoch,
`claimProtocolFees` daily.

## 6. Backup, restore, disaster recovery

**Backup.** On the node server, from cron, with a copy off the box:
```bash
pg_dump -Fc "$POSTGRES_DSN" -f ~/tg-node/backups/telegraph-$(date -u +%Y%m%dT%H%M%SZ).dump
```
(`scripts/prod/backup.sh` does this with checks and retention; set `EXPECT_DB`, `ENV_FILE`, `DIR`, `COPY_CMD`.)
Back up too: `~/tg-node/.env`, the libp2p key, the delivery journal, and (on the Clef server) the Clef
keystore, master seed and passwords. The leaf files are in the public bucket.

**Restore** (into a new, empty database; the node stopped):
```bash
sudo -u postgres createdb -O telegraph telegraph_restored
pg_restore --no-owner --no-acl -d postgres://telegraph:<pw>@127.0.0.1:5432/telegraph_restored <file>.dump
```
Point `POSTGRES_DSN` at it, run `scripts/ops/db-init.sh --env ~/tg-node/.env` (adds any migration the dump lacks
and the network row), `preflight.sh`, then start.

| Lost | Do |
|---|---|
| The node box | New box: N2-N8 with the same `.env` and the newest dump restored (above). The Clef server and the chain are untouched. Never run the old and the new node at once: one key, two nodes, their transactions replace each other |
| The database, no dump | Pause first (owner Safe `pause()`): the node's record of charges since the last root is gone. Start on a fresh database with `CHAIN_SYNC_BLOCK` = the deploy block; it rebuilds miners and roots from the chain. Unpause once `/v1/ledger/roots` shows the active root |
| The database, dump one epoch old | Restore it, then N5 (it adds any migration the dump lacks). The node re-reads the chain from the last block in the restored database, so miners and roots catch up. Charges taken after the dump are not in it: compare `/v1/ledger/roots` with `stateSequence()` before unpausing (report-only: not rehearsed, no epoch closed in the fork run) |
| The node key (Clef server gone, no backup) | Pause, then a new Clef (`init`), `setSettlementOracle` + `setVolumeOracle` from the owner Safe, new `VALIDATOR_ADDRESS` in `.env`, restart, unpause |
| The guardian key | Owner Safe `setLedgerGuardian(<new>)`; new key in `/opt/ledgerwatch/env` (K2); restart the watcher |
| An owner Safe signer | Safe UI: remove the signer, add a new one, keep the threshold. If the threshold can no longer be met the diamond can never be upgraded or unpaused again: keep spare signers |
| The deployer key | Before D11: deploy again with a new deployer. After D11: nothing to do |

## 7. Bootstrap and emergency table

| Scenario | What you see | Fix |
|---|---|---|
| Deploy stops halfway (RPC error, Ctrl-C, crash) | D4 exits before `ONCHAIN EXECUTION COMPLETE`; `run-latest.json` has unsent transactions | Same D4 command with `--resume`. Never without it |
| A launch value missing on a live chain | D4: `live chain: set JOB_BASE_PRICE_USDC` (or the other three); nothing sent | Fill it in `deploy.env` (Ahmad's number), load, D4 again |
| Wrong USDC address | D3: `USDC is not Circle's`. If deployed anyway: D7 `USDC is Circle's` FAIL; the node refuses `the diamond settles in 0x…, not USDC` | Before any deposit the owner can `setUSDCToken(<Circle USDC>)`. After deposits it cannot change: deploy a new diamond |
| RPC points at another chain | D3: `WRONG CHAIN`. Node: preflight `RPC is chain X but CHAIN_ID is Y`; the node refuses `BASE_RPC_URL is chain X` | Fix `RPC` / `BASE_RPC_URL` |
| Owner handover started, not accepted | `pendingOwner()` = the Safe, `owner()` = the deployer; verify-deployment FAIL `no ownership transfer pending` | Safe executes `acceptOwnership()`. Wrong Safe: `transferOwnership(0x0)` from the deployer, D11 again |
| Guardian not set | D4 refuses `live chain: set LEDGER_GUARDIAN`. A wrong guardian: D8 shows another address; the watcher alerts `this watcher sends as 0x… but the diamond's ledger guardian is 0x…` | `setLedgerGuardian(<watcher address>)` from the owner |
| Gas Subsidy Pool empty | `audit.sh` FAIL `Gas Subsidy Pool (wei): 0 < 50000000000000000` (rehearsed); dashboard C31 fails. Settlement goes on and the node key's balance falls each send (not rehearsed: no root was sent) | `fundGasSubsidyPool()` with ETH from any wallet |
| Facilitator down | `/readyz` `x402_facilitator` fails; x402 asks fail before payment; escrow asks work | Another facilitator in `FACILITATOR_URL` (N6 check), restart; or `X402_DISABLED=true` |
| Facilitator serves the wrong network | N6: the network is not in `/supported`. Preflight fails and `/readyz` `x402_facilitator` shows `facilitator does not list <network>`. Asks fail before work: log `no_facilitator_for_network` | As above |
| Clef down or locked | `/readyz` `node_signer` shows `Clef not reachable at VALIDATOR_SIGNER_URL` (non-critical: asks continue; a locked Clef still answers, so only the next send shows it). The root stays `built`, and the log shows a signer error | Restart Clef (`systemctl restart telegraph-clef`); after a reboot unlock it (`setup-server.sh rules <diamond> <ip>` restarts it with its stored password). Check `curl <clef>:8550` answers; the dashboard shows the `node_signer` row |
| Node started before migrations | The node refuses: `mainnet mode: 54 problem(s): migration 0001 is not applied (missing spot_checks)…` | N5, then start |
| Wrong diamond in the node env | preflight FAIL; the node refuses `DIAMOND_ADDRESS … has no contract` or `the diamond accepts settlement from …` (rehearsed: `DIAMOND_ADDRESS 0x…dEaD has no contract on chain 8453`) | Fix `DIAMOND_ADDRESS` and `CONTRACT_ADDRESS`, rerun N5 (network row), start |
| Deployer key leaked before the handover | Nothing visible until the attacker acts | Do not hand over. Deploy a new diamond with a new deployer (K3, D2-D12); nothing of users is in the old one |
| Deployer key leaked after the handover | Nothing: it can call no owner function | Move its leftover ETH out |
| Root not sent (`/v1/ledger/roots` stays `built` past `sends at`) | `SIG.settle_hold` red; log `settlement transaction would revert` or a Clef error | The log line says why: Clef down, paused, gas, block spacing ([troubleshooting.md](../troubleshooting.md)) |
| Root not activated N min after due | Watcher alert `root <seq> not activated <N> min after it was due`; `/v1/ledger/roots` stays `accepted` | The keeper (in the node, every 15 s) is down or stuck: check the node runs and its log for `activateLedger`. Anyone can activate it: `cast send $DIAMOND 'activateLedger(uint64)' <seq>` from any funded wallet |
| Watcher challenged a root or sent `guardianHalt` | Diamond paused, pending roots vetoed, watcher alert | [runbook §5](../mainnet-runbook.md): read the alert; rotate the node key if it may be stolen; owner Safe `unpause()` |
| Node key leaked | `EntitlementRootsProposed` for an epoch the node did not build | Owner Safe: `pause()`, `vetoEntitlementRootsThrough(<stateSequence>)`; `setup-server.sh rotate`; `setSettlementOracle` + `setVolumeOracle`; restart the node; `unpause()` |
| Owner Safe compromised | Admin events you did not make (`audit.sh` pages) | No on-chain fix: the owner can upgrade anything. Prevent it: threshold 2+, signers on separate devices |

## 8. Rehearse on a fork

Do the whole page on a local fork before the real chain. Same commands; these stand in:

| Real | On the fork |
|---|---|
| `RPC` | `anvil --fork-url <archive RPC> --port 8545 --block-time 2` (it keeps the chain's id; real USDC) |
| Safe UI | a real Safe made on the fork from 3 test keys, transactions signed by 2 of them |
| Clef server | `setup-server.sh` with `SYSTEMD=0 CLEF_HOME=<dir> CLEF_PORT=<port>`, as your user |
| Hosted facilitator | `scripts/mainnet/x402-facilitator -network eip155:<id>` (fork only: hosted ones cannot see a fork) |
| Public bucket, webhook | `python3 -m http.server` on the publish dir; a local listener |
| Miner YAML host | `MINER_ALLOWED_HOSTS=127.0.0.1:<mock port>,127.0.0.1:<yaml port>` in the node env (a loopback miner is refused otherwise) |
| Chain clock | `cast rpc anvil_setTime $(( $(date +%s) + 600 ))` after the fork starts: its blocks run behind the wall clock, so `/readyz` `chain_rpc` fails and payments read `authorization is not yet valid` |
| x402 payer | N10's line plus `-rpc <fork rpc>` |
| Epoch | `EPOCH_DURATION_SECONDS=3900`, `BLOCK_MIN_SPACING_SECONDS=1800`; move the chain's clock past the activation delay with `cast rpc evm_increaseTime 21600` |
| Funds | `cast rpc anvil_setBalance`; USDC via `scripts/mainnet/fork-rehearsal.sh`'s `give_usdc` (slot 9) |

`scripts/mainnet/fork-rehearsal.sh` runs the same genesis end to end with paid traffic and the ledger's
bad cases; this page is the operator's path through it.
