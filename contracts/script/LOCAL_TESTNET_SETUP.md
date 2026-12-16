# Local Testnet Setup Guide - Complete with All Values

This guide provides everything you need to test subnet request processing on a local testnet.

## Prerequisites

1. **Foundry (Anvil & Forge)** - Install if not already:
   ```bash
   curl -L https://foundry.paradigm.xyz | bash
   foundryup
   ```

2. **Anvil running** - Start in a separate terminal:
   ```bash
   anvil --port 8545 --chain-id 31337
   ```

3. **Cassandra running** - Your local instance on port 9042

4. **Application dependencies** - Go modules installed

## Quick Start

### Step 1: Start Anvil (Terminal 1)

```bash
anvil --port 8545 --chain-id 31337
```

Keep this running. You'll see:
- Available accounts with private keys
- RPC URL: `http://127.0.0.1:8545`

### Step 2: Run Complete Setup Script (Terminal 2)

```bash
cd /home/mtalhasaleem/MT/TG/FSD/Telegraph/Telegraph/contracts/script
chmod +x test-local-subnet-complete.sh
./test-local-subnet-complete.sh
```

This script will:
1. ✅ Check if Anvil is running
2. ✅ Deploy all contracts (Port, TAO Token, Callback Contract)
3. ✅ Configure fees and permissions
4. ✅ Update `.env` file with contract address
5. ✅ Update database with local network
6. ✅ Emit a SubnetRequestOut event
7. ✅ Check database for processed request

### Step 3: Start Application (Terminal 3)

```bash
cd /home/mtalhasaleem/MT/TG/FSD/Telegraph/Telegraph
go run main.go
```

### Step 4: Monitor Processing (Terminal 4)

```bash
# Watch logs
journalctl -u telegraph -f | grep -iE "SubnetRequestOut|Handling|miner-dispatcher|Successfully"

# Or if running directly
# The output will show in Terminal 3
```

## Manual Setup (If Script Fails)

### 1. Deploy Contracts

```bash
cd /home/mtalhasaleem/MT/TG/FSD/Telegraph/Telegraph/contracts

# Set private key (first Anvil account)
export PRIVATE_KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80

# Deploy everything
forge script script/SetupLocalTestnet.s.sol:SetupLocalTestnet \
  --rpc-url http://localhost:8545 \
  --broadcast \
  --private-key $PRIVATE_KEY
```

**Note the addresses from output:**
- `EXPORT_PORT_ADDRESS=0x...`
- `EXPORT_CALLBACK_CONTRACT=0x...`
- `EXPORT_TAO_TOKEN=0x...`

### 2. Update .env File

```bash
cd /home/mtalhasaleem/MT/TG/FSD/Telegraph/Telegraph

# Update these values in .env
CONTRACT_ADDRESS="0x[PORT_ADDRESS_FROM_STEP_1]"
CHAIN_ID=31337
EVM_HTTP_URL="http://localhost:8545"
EVM_WSS_URL="ws://localhost:8545"
```

### 3. Update Database

```bash
cqlsh localhost 9042 <<EOF
USE telegraph;
TRUNCATE network;
INSERT INTO network (id, chainid, chaintype, contractaddress, evmhttpurl, evmwssurl, name) 
VALUES (uuid(), 31337, 'EVM', '0x[PORT_ADDRESS]', 
        'http://localhost:8545',
        'ws://localhost:8545',
        'LOCAL-TESTNET');
EOF
```

### 4. Emit SubnetRequestOut Event

```bash
cd /home/mtalhasaleem/MT/TG/FSD/Telegraph/Telegraph/contracts

export PORT_ADDRESS=0x[PORT_ADDRESS]
export CALLBACK_CONTRACT=0x[CALLBACK_CONTRACT]
export PRIVATE_KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80

forge script script/EmitSubnetRequest.s.sol:EmitSubnet1Chat \
  --rpc-url http://localhost:8545 \
  --broadcast \
  --private-key $PRIVATE_KEY
```

## What Gets Deployed

The `SetupLocalTestnet.s.sol` script deploys:

1. **MockERC20 (TAO Token)**
   - Name: "TAO"
   - Symbol: "TAO"
   - Mints 1000 TAO to deployer

2. **MockSubnetReceiver (Callback Contract)**
   - Implements `subnetMessage` function
   - Required by Port contract for subnet requests

3. **PortContract (via Proxy)**
   - Chain ID: 31337
   - Name: "Telegraph"
   - Symbol: "MSG"
   - Configured with:
     - Distribution contract: `0x1000`
     - TAO token address: [deployed TAO token]
     - Default TAO fee: 0.05 ether
     - Subnet inference TAO fee: 0.05 ether
     - TAO allowed for subnet 1

## Test Event Details

The `EmitSubnetRequest.s.sol` script emits a SubnetRequestOut event with:

- **Subnet ID**: 1 (Apex SN1)
- **Endpoint**: `/subnet/1/chat`
- **Parameters**:
  - Model: "gpt-4"
  - RoleContent: "user|Hello, how are you?"
  - Temperature: 0.7
  - MaxTokens: 100
  - TopP: 0.9
  - Stream: false
  - Logprobs: false

## Expected Flow

1. **Event Emitted** → Anvil blockchain
2. **Listener Detects** → WebSocket subscription picks up event
3. **Request Processed** → `handleSubnetRequest()` called
4. **Dispatcher Routes** → Subnet-dispatcher processes request
5. **API Called** → Subnet 1 API endpoint called
6. **Response Mapped** → Response converted to on-chain format
7. **Transaction Created** → Stored in database
8. **Transaction Signed** → Ready for submission

## Verification

### Check Logs

```bash
# Application logs
journalctl -u telegraph | grep -iE "SubnetRequestOut|Handling|Successfully"

# Should see:
# - "Received SubnetRequestOut event"
# - "Handling SubnetRequestOut event for SubnetId: 1"
# - "Using miner-dispatcher for subnet: 1"
# - "Successfully processed subnet request via dispatcher"
```

### Check Database

```bash
cqlsh localhost 9042

USE telegraph;

# Check subnet requests
SELECT subnet_id, request_type, success, response_time_ms, created_at 
FROM subnet_requests 
ORDER BY created_at DESC 
LIMIT 5;

# Check transactions
SELECT hash, event, issubnettx, confirmed, detectiontime 
FROM transaction 
WHERE issubnettx = true 
ORDER BY detectiontime DESC 
LIMIT 5;
```

### Check Contract Events

```bash
# Using cast (Foundry)
cast logs --from-block latest --rpc-url http://localhost:8545 | grep SubnetRequestOut
```

## Troubleshooting

### Contract Deployment Fails

- Check Anvil is running: `curl http://localhost:8545`
- Verify private key is correct
- Check Forge is installed: `forge --version`

### Event Not Detected

- Verify contract address in `.env` matches deployed address
- Check database network configuration
- Verify WebSocket URL: `ws://localhost:8545`
- Check application logs for connection errors

### Dispatcher Not Processing

- Check dispatcher initialization logs
- Verify subnet 1 is registered in `subnets.yaml`
- Check API keys are set (if required)
- Review dispatcher logs for errors

### Database Not Updated

- Verify Cassandra is running
- Check database connection in logs
- Verify transaction service is working
- Check for database errors in logs

## Files Created

- `SetupLocalTestnet.s.sol` - Deploys all contracts and configures them
- `EmitSubnetRequest.s.sol` - Emits SubnetRequestOut event
- `test-local-subnet-complete.sh` - Complete automated test script

## Next Steps

After successful setup:

1. **Test Different Subnets**: Modify `EmitSubnetRequest.s.sol` to test other subnets (18, 19, 22, etc.)
2. **Test Different Endpoints**: Change endpoint and parameters
3. **Monitor Performance**: Check response times in database
4. **Test Error Handling**: Try invalid parameters
5. **Test Fallback**: Disable dispatcher to test direct service calls

## Support

If you encounter issues:
1. Check all logs: `journalctl -u telegraph`
2. Verify Anvil is running: `curl http://localhost:8545`
3. Check contract addresses match in `.env` and database
4. Review this guide's troubleshooting section

