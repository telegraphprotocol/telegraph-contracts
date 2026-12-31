# Node Deployment

How to build, configure, and run a Telegraph protocol node in production.

## 1. Prerequisites

- Go 1.25+
- Foundry (`forge` + `cast`)
- PostgreSQL 16
- Base Sepolia RPC access (Alchemy recommended)
- Base Sepolia ETH for gas (testnet faucet available)

## 2. Build

```bash
cd Telegraph
go build -o /usr/local/bin/telegraph .
```

## 3. Environment Configuration

Copy `.env.example` to `.env` and fill in:

| Variable | Required | Description |
|---|---|---|
| `PRIVATE_KEY` | Yes | Node wallet private key (must have Base Sepolia ETH) |
| `DB_URL` or `POSTGRES_DSN` | Yes | PostgreSQL connection string |
| `EVM_HTTP_URL` | Yes | Base Sepolia RPC URL |
| `EVM_WSS_URL` | No | Base Sepolia WebSocket RPC for event listener |
| `DIAMOND_ADDRESS` | Yes | Diamond proxy address on Base Sepolia |
| `PORT` | No | HTTP server port (default 7044) |
| `DAEMON_CYCLE_INTERVAL` | No | Collector daemon cycle interval (e.g., `30m`) |
| `VALIDATOR_KEY` | Yes* | Signs `submitEpoch` (with the ledger root), `activateLedger` and `setIntentVolumes`. *Or `VALIDATOR_SIGNER_URL` + `VALIDATOR_ADDRESS` to sign through Clef (required on mainnet; see mainnet-runbook.md §1.1) |
| `EPOCH_DURATION_SECONDS` | No | Epoch (block) length in seconds (default `28800`, 8 h; at most `259200`; quiet epochs are skipped). Lower for testing |
| `LEDGER_PUBLISH_DIR`, `LEDGER_PUBLIC_URL` | No | Where the node writes each ledger root's leaf file and each epoch's evidence file, and the public URL that folder is synced to (the watcher and the withdrawal fallback read it). See [dev-docs/env.md](dev-docs/env.md) |
| `BOND_FROM_ESCROW` | No | `true` turns on `POST /v1/escrow/bond-attestation` (bonds paid from escrow). The diamond's `bondFromEscrowConfig()` must name this node's key as attester; apply migration 0049 first. Only ONE node may run it with the attester key: the holds live in that node's database, so a second node co-signing with the same key cannot see them and could vouch for the same money twice. Default off |
| `MIN_NODE_WEI` | No | Node key balance below which `/readyz` lists `node_gas` as degraded (default `10000000000000000`, 0.01 ETH) |
| `OPS_LISTEN_ADDR` | No | Private listener for `GET /ops/status.json` (default `127.0.0.1:7149`, `off` disables). Keep it off the public interface |
| `DISCORD_ALERT_WEBHOOK_URL` | No | Discord webhook for operator alerts (database down, refused delivery, stuck epoch close). Empty turns them off |
| `ALERT_SOURCE` | No | Node name shown on every Discord alert (default: host name) |
| `OPS_TOKEN` | No | Bearer token `/ops/status.json` requires when set (32+ random bytes) |
| `DELIVERY_JOURNAL_PATH` | No | On-disk spill for billed deliveries the database refuses (default `data/delivery-journal.jsonl`). Put it on a volume that survives restarts; the node replays it into Postgres on its own |
| `BLOCK_FINALITY_TAG` | No | Block tag the listener follows: `safe` (default), `finalized`, or `latest` |
| `FACILITATOR_URL` | No | x402 facilitator (default `https://facilitator.payai.network`) |
| `BASE_RECEIVING_ADDRESS` | No | Leave unset — payments then route to `DIAMOND_ADDRESS`. See [x402-payment.md](x402-payment.md) |
| `INTERNAL_SECRET` | Yes* | Shared secret for `/internal/*` routes. Required whenever those are reachable |
| `VALIDATE_ALLOW_OPEN` | No | `1` re-opens the miner-validate endpoint without auth. Off by default; for local tooling only |
| `MINER_DEFAULT_RATE_PER_MIN` | No | Node-wide ceiling for miners that declare no rate limit (default `600`, `0` disables). See [yaml-standard.md](yaml-standard.md) |

No miner credential is an environment variable. Per-miner names such as `LITELLM_MASTER_KEY`, `BITMIND_API_KEY` or `ZEUS_API_KEY` are inert and safe to delete. Install keys per slug — see [env.md](dev-docs/env.md#subnet-api-keys).

**The `.env` file is authoritative** — the node reads all config from here. Preserve it unchanged after initial setup; only modify when adding new integrations or changing infrastructure.

### Block finality

`BLOCK_FINALITY_TAG` decides which block the listener treats as real. The default
`safe` trails the head by roughly a minute on Base but cannot be reorged out from
under you.

`latest` removes that lag and is useful when iterating, but the node will then act on
events that can still disappear — a registration or payment can be processed and then
un-happen. The node logs a warning on startup when it is following `latest` on a
non-local chain. Do not run production this way.

Anvil and other local chains default to `latest` automatically, since a chain you mine
yourself has nothing to reorg.

## 4. PostgreSQL Setup

```bash
# Create database and user
sudo -u postgres psql -c "CREATE USER telegraph WITH PASSWORD 'telegraph';"
sudo -u postgres psql -c "CREATE DATABASE telegraph OWNER telegraph;"

# Apply the schema — required, and required again after upgrades
psql "$POSTGRES_DSN" -f schema.sql

# Then every migration, in filename order — schema.sql is a frozen baseline
# and no longer carries changes made after it (see docs/dev-docs/migration.md)
for f in migrations/*.sql; do psql "$POSTGRES_DSN" -f "$f"; done
# (all are idempotent; `scripts/ops/db-init.sh` does the same)
# Apply BEFORE starting a new binary. This release needs 0066_delivery_dead_letters.sql and
# 0067_epoch_close_audit.sql. The node does not run migrations itself: mainnet refuses to start on a
# schema that is behind, other networks log it and post a Discord alert at start.

# Ensure ownership of all tables
sudo -u postgres psql -d telegraph -c "ALTER TABLE <table> OWNER TO telegraph;"
```

DB ownership errors manifest as permission-denied errors during node startup. Run `ALTER TABLE ... OWNER TO telegraph` on any table showing errors.

**Re-apply `schema.sql` *and every file in `migrations/`* after every upgrade.** Both
are idempotent (`CREATE TABLE IF NOT EXISTS`, `ADD COLUMN IF NOT EXISTS`), so running
them against a live database is safe.

`schema.sql` is a **frozen baseline** — a snapshot of a fresh database's shape, which
no longer receives new tables, columns or indexes. Every schema change since the freeze
lives in its own numbered file under `migrations/`, so applying `schema.sql` alone
leaves a database missing everything added after it. Apply migrations **before**
starting the new binary: code that reads a column its migration has not created yet
fails every query against that table. See `docs/dev-docs/migration.md` for the
convention and for how to add a schema change.

Skipping it is worse than it sounds, because the money path degrades quietly rather
than failing. A node whose `epoch_blocks` or `epoch_deliveries` tables are missing logs
a warning at startup and then runs with durable settlement silently disabled — epochs
appear to close normally and nothing is persisted. The tables that matter:

| Table | If missing |
|---|---|
| `epoch_blocks` | No durable epoch record; a crash mid-submit loses the epoch, and failed epochs cannot be carried forward |
| `epoch_deliveries` | Per-signal receipts lost; epoch totals fall back to in-memory state |
| `epoch_claims` | Miners cannot construct the proof needed to withdraw |
| `miner_lifetime_gross` | Lifetime totals restart at zero, so merkle leaves understate what miners have earned |

`epoch_claims` and `miner_lifetime_gross` are also created at runtime by their stores as
a safety net, but `schema.sql` is the schema of record.

Confirm after applying:

```bash
psql "$POSTGRES_DSN" -tAc "SELECT tablename FROM pg_tables WHERE schemaname='public'
  AND tablename IN ('epoch_blocks','epoch_deliveries','epoch_claims','miner_lifetime_gross')
  ORDER BY 1;"
```

## 5. Systemd Service

Create `/etc/systemd/system/telegraph.service`:

```ini
[Unit]
Description=Telegraph Protocol Node
After=network.target postgresql.service

[Service]
Type=simple
User=root
ExecStart=/usr/local/bin/telegraph
WorkingDirectory=/home/<user>/Telegraph
Restart=always
RestartSec=5
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
```

Enable and start:

```bash
sudo systemctl daemon-reload
sudo systemctl enable telegraph
sudo systemctl start telegraph
```

## 6. Logs

The node logs to the systemd journal:

```bash
# Tail logs
sudo journalctl -u telegraph -f

# Recent logs with filtering
sudo journalctl -u telegraph --since "5 min ago"

# Search for specific components
sudo journalctl -u telegraph | grep "listener\|scorer\|daemon\|dispatch"
```

## 7. Restart Procedure

```bash
sudo systemctl restart telegraph
sleep 5
sudo journalctl -u telegraph --no-pager -n 30  # Verify startup
```

**Common restart issue**: If port 7044 is already bound (orphaned process), kill the old process first:

```bash
sudo ss -tlnp | grep 7044    # Check what's on the port
sudo kill <pid>                # Kill orphaned process
sudo systemctl restart telegraph
```

## 8. Nonce Races with cast send

The node's own signers no longer race each other. Epoch settlement, x402 escrow
crediting and the volume-oracle push all sign from `VALIDATOR_KEY`, and all three
allocate through `pkg/nonce`, which holds a per-address lock across allocation and
broadcast. Before that they each called `PendingNonceAt` independently, and two
allocating before either broadcast would take the same nonce — one transaction
silently replacing the other, losing a payment or an epoch.

That does **not** extend to `cast send` from your shell, which knows nothing about the
node's in-process lock. Manual transactions signed with the same key still race it.
Either use a different key for operational commands, or retry:

```bash
for i in $(seq 1 5); do
  cast send --rpc-url "$RPC" --private-key "$KEY" "$DIAMOND" "function(...)" ... && break
  sleep 3
done
```

## 9. Collector YAMLs

Integration YAMLs live in `scripts/collectors/`. The collector serves them on port 7044 at `/collectors/<name>.yaml`. These are loaded on-chain via `registerMiner()` — miners/IPFS URLs serve the YAML, the collector serves local copies for the node's own miners.

To add a new collector YAML:
1. Create the YAML file in `scripts/collectors/`
2. Compute its SHA-256 hash
3. Register on-chain: `cast send $DIAMOND "registerMiner(string,bytes32,address,uint256,string[])"`

For the YAML schema reference, see [yaml-standard.md](yaml-standard.md).

## 10. Backup

Before making significant changes:

```bash
# Backup the binary, env, collectors, and DB
mkdir -p ~/deploy-backup-$(date +%Y%m%d)
sudo cp /usr/local/bin/telegraph ~/deploy-backup-$(date +%Y%m%d)/
cp .env ~/deploy-backup-$(date +%Y%m%d)/
cp -r scripts/collectors ~/deploy-backup-$(date +%Y%m%d)/
sudo -u postgres pg_dump telegraph > ~/deploy-backup-$(date +%Y%m%d)/telegraph-db.sql
sudo cp /etc/systemd/system/telegraph.service ~/deploy-backup-$(date +%Y%m%d)/telegraph.service.bak
```

## 11. Contract Deployment

Contracts are deployed via Foundry scripts in `contracts/script/`:

```bash
cd contracts
source ../.env
forge script script/FullDeploy.s.sol \
  --rpc-url $EVM_HTTP_URL --broadcast \
  --libraries evm/AuthLib.sol:AuthLib:0x9107d79604Fc3DefF9831c4b06fd05e7add51F19 \
  --libraries evm/libraries/BLS.sol:BLS:0x9eA9fD72a8Ec047A96132246064Cc5c0b853C4c0
```

### Binding the deployment to real USDC

`DeployProd.s.sol` reads `USDC_ADDRESS`. Set it to the chain's canonical USDC for any
deployment that has to take real payments:

```bash
USDC_ADDRESS=0x036CbD53842c5426634e7929541eC2318f3dCF7e GENESIS_BLS_BYPASS=true \
forge script script/DeployProd.s.sol:DeployProd --rpc-url $EVM_HTTP_URL --broadcast --slow --skip-simulation --gas-estimate-multiplier 110
```

`GENESIS_BLS_BYPASS=true` turns the BLS bypass on, on the test chains (31337, 11155111, 84532)
only; it is never on by default. A live chain refuses it (decision 2): there DeployProd
approves the seat of `VALIDATOR_MANAGER`, and `script/SeatValidator.s.sol` registers our
validator with its BLS proof (docs/ops/contracts.md, "Base deploy").

Left unset, the script deploys a publicly mintable mock so local and Anvil runs work
unchanged. That default is fine for development and useless for anything else:
facilitators only settle tokens they recognise, so a node on a mock token issues 402
challenges nobody can pay.

Choose this at deploy time (on testnet, `AdminImportFacet.forceSetUSDCToken` can switch it; see troubleshooting.md, USDC token). Repointing an existing diamond is not equivalent —
x402 credits and the epoch's x402 booking count only `held - usdcObligations()`, and
`usdcObligations()` includes all escrow and job budgets, so a diamond that already
carries escrow ends up holding zero of the new token against live obligations and every
ledger activation with credits reverts (`setUSDCToken` refuses while USDC is owed).

Record the deploy block: a fresh node needs `DEPLOY_BLOCK` (or `CHAIN_SYNC_BLOCK`) to
start syncing from it. Without it the listener bootstraps from the chain head and never
sees the events the deployment itself emitted, so the prefix registry and the
canonical intent set come up empty.

Post-deployment configuration (local chain 31337 only: it makes the deployer the
Treasury and turns BLS off):

```bash
forge script script/ConfigureDiamond.s.sol \
  --rpc-url $EVM_HTTP_URL --broadcast
```

Add the child intents miners will serve. DeployProd seeds only the 112 prefixes, and a
miner cannot register on a prefix. Pass a catalog file (specs included) relative to `contracts/`:

```bash
DIAMOND_ADDRESS=$DIAMOND_ADDRESS RPC_URL=$EVM_HTTP_URL PRIVATE_KEY=$ADMIN_KEY \
  INTENTS_FILE=script/intents/fx_now.json ./scripts/prod/register-intents.sh
```

## 12. Health Check

Verify the node is operational:

```bash
# HTTP endpoint
curl -s http://127.0.0.1:7044/daemon/health

# Check active miners
curl -s http://127.0.0.1:7044/miner-dispatcher/integrations | jq '.'

# Check epoch state
sudo journalctl -u telegraph | grep "epoch_scorer.*scoring cycle complete" | tail -1
```
