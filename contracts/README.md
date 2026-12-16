# Smart Contracts Testing Guide

This directory contains the smart contracts for the Telegraph Bridge project and their test suites.

## Prerequisites

### Installing Foundry

If you haven't installed Foundry yet, run:

```bash
curl -L https://foundry.paradigm.xyz | bash
foundryup
```

Verify installation:
```bash
forge --version
```

### Setting Up the Environment

Make sure you're in the `contracts` directory:

```bash
cd contracts
```

Ensure Foundry is in your PATH (if not already):
```bash
export PATH="$HOME/.foundry/bin:$PATH"
```

## Running Tests

### Run All Tests

Run all test files:
make sure you are in `Telegraph/contracts/`
```bash
forge test -vvv
```

Or with Foundry in PATH explicitly:

```bash
export PATH="$HOME/.foundry/bin:$PATH" && forge test
```

### Run Specific Test File

Run tests from a specific file:

```bash
# Deployment tests
forge test --match-path "tests/Deployment.t.sol"

# PortContract integration tests
forge test --match-path "tests/PortContractIntegration.t.sol"

# Proxy integration tests
forge test --match-path "tests/ProxyIntegration.t.sol"
```

### Run Specific Test Contract

Run all tests in a specific contract:

```bash
# Deployment tests
forge test --match-contract DeploymentTest

# PortContract integration tests
forge test --match-contract PortContractIntegrationTest

# Proxy integration tests
forge test --match-contract ProxyIntegrationTest
```

### Run Specific Test Function

Run a single test function:

```bash
# Example: Test proxy deployment
forge test --match-test testDeployProxyWithImplementation

# Example: Test outbound message
forge test --match-test testOutboundMessage

# Example: Test signer addition
forge test --match-test testAddSignerWithEntryFee
```

### Verbose Output

Get more detailed output:

```bash
# Level 1: Show logs for failing tests
forge test -v

# Level 2: Show logs for all tests
forge test -vv

# Level 3: Show execution traces
forge test -vvv

# Level 4: Show execution traces and setup traces
forge test -vvvv

# Level 5: Show execution traces, setup traces, and stack traces
forge test -vvvvv
```

### Gas Reporting

View gas usage for each test:

```bash
forge test --gas-report
```

### Test Coverage

Generate test coverage report:

```bash
forge coverage
```

View coverage in a browser:

```bash
forge coverage --report lcov
genhtml lcov.info -o coverage
# Then open coverage/index.html in your browser
```

### Run Tests with Specific Options

```bash
# Run tests and show gas report
forge test --gas-report

# Run tests with specific number of fuzz runs
forge test --fuzz-runs 1000

# Run tests and stop on first failure
forge test --fail-fast

# Run tests in parallel (faster)
forge test --parallel

# Run tests with specific fork URL (for fork testing)
forge test --fork-url https://eth-mainnet.alchemyapi.io/v2/YOUR_KEY
```

## Test Files Overview

### `Deployment.t.sol`
Tests for contract deployment and initialization:
- ProxyDataBuilder deployment
- PortContract implementation deployment
- TelegraphUpgradeableProxy deployment
- Contract initialization via proxy
- Proxy delegation verification
- State verification after initialization

### `PortContractIntegration.t.sol`
Comprehensive integration tests for PortContract:
- **AuthLib Integration**: Owner management, authorization flows
- **Configuration**: Entry fees, chain ID, chain types, price mappings
- **Signer Management**: Adding/removing signers, entry fees
- **Cross-Chain Operations**: Outbound messages, validations
- **Reward System**: Reward claiming, unclaimed rewards
- **Subnet Operations**: Subnet message handling
- **ERC20 Token**: Token info and supply
- **View Functions**: Signers, super admins

### `ProxyIntegration.t.sol`
Tests for proxy functionality and upgrades.

## Common Test Commands

### Quick Test Run
```bash
forge test
```

### Run with Verbose Output
```bash
forge test -vv
```

### Run Specific Test Suite
```bash
forge test --match-contract PortContractIntegrationTest
```

### Run Single Test
```bash
forge test --match-test testOutboundMessage -vv
```

### Run Tests and Generate Coverage
```bash
forge coverage
```

## Troubleshooting

### Command Not Found
If you get `Command 'forge' not found`:

```bash
export PATH="$HOME/.foundry/bin:$PATH"
```

Or add to your `~/.bashrc` or `~/.zshrc`:
```bash
export PATH="$HOME/.foundry/bin:$PATH"
```

### Compilation Errors
If you encounter compilation errors:

1. Clean the cache:
```bash
forge clean
```

2. Update dependencies:
```bash
forge update
```

3. Rebuild:
```bash
forge build
```

### Test Failures
For detailed failure information:

```bash
forge test -vvvv
```

This will show execution traces and help identify where tests are failing.

## Project Structure

```
contracts/
├── evm/                    # Smart contract source files
│   ├── Port.sol           # Main PortContract
│   ├── Proxy.sol          # Upgradeable proxy
│   ├── ProxyDataBuilder.sol
│   └── PortToken.sol
├── tests/                  # Test files
│   ├── Deployment.t.sol
│   ├── PortContractIntegration.t.sol
│   └── ProxyIntegration.t.sol
├── lib/                    # Dependencies (forge-std, etc.)
├── out/                    # Compilation output
├── cache/                  # Foundry cache
├── foundry.toml           # Foundry configuration
└── README.md              # This file
```

## Additional Resources

- [Foundry Book](https://book.getfoundry.sh/)
- [Foundry GitHub](https://github.com/foundry-rs/foundry)
- [Forge Reference](https://book.getfoundry.sh/reference/forge/forge-test)

## Deployment and Setup Scripts

### Overview

The project includes scripts for deploying and configuring the Port contract for local development and testing.

### Step 1: Deploy Contracts

Deploy the Port contract to local Anvil chains using the deployment script:

```bash
# From the project root directory
./tests/deploy-and-configure.sh
```

This script will:
- Check prerequisites (forge, anvil, cast, cqlsh)
- Start Anvil chains on ports 8545 (Chain 1) and 8546 (Chain 2)
- Deploy Port contracts to both chains
- Update configuration files (`local-telegraph.sh`, `local-telegraph.env`)
- Update Cassandra database with network information

**Important**: The script outputs contract addresses. Chain 1 (31337) will be used as the bitmind subnet 34 network.

**Note**: If Anvil is restarted, all contract state is lost. You'll need to redeploy.

### Step 2: Configure Port Contract

After deployment, configure the Port contract with TAO tokens, fees, and subnet settings:

```bash
# From the contracts directory
cd contracts
./run-setup.sh
```

This script will:
- Read the contract address from `local-telegraph.env`
- Deploy a TAO token
- Configure fee values (cross-chain, subnet inference, default)
- Enable subnet 34 in supported subnets
- Allow TAO tokens for subnets 0 (cross-chain), 1, and 34 (bitmind)

#### Manual Setup (Alternative)

If you prefer to run the setup script manually:

```bash
cd contracts

# Set required environment variables
export PORT_ADDRESS="<contract_address_from_deployment>"
export PRIVATE_KEY="0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"

# Optional: Customize fees (defaults are provided)
export CROSS_CHAIN_TAO_FEE=10000000000000000      # 0.01 ether
export SUBNET_INFERENCE_TAO_FEE=1000000000000000000  # 1 ether
export DEFAULT_TAO_FEE=1000000000000000000        # 1 ether

# Optional: Set distribution contract (defaults to deployer address)
export DISTRIBUTION_CONTRACT="0x..."

# Optional: Deploy dummy ERC20 token for subnet 34
export DEPLOY_DUMMY_TOKEN_SUBNET34=true
export SUBNET34_TOKEN_FEE=500000000000000000  # 0.5 ether

# Run the setup script
forge script script/SetupPort.s.sol:SetupPort \
    --rpc-url http://localhost:8545 \
    --broadcast \
    --private-key $PRIVATE_KEY \
    -vvv
```

### Step 3: Verify Setup

After running the setup script, verify the configuration:

```bash
# Check contract state using cast
cast call <PORT_ADDRESS> "taoTokenAddress()" --rpc-url http://localhost:8545
cast call <PORT_ADDRESS> "supportedSubnets(uint256)" 34 --rpc-url http://localhost:8545
cast call <PORT_ADDRESS> "allowedSubnetTokens(uint256,address)" 34 <TAO_TOKEN_ADDRESS> --rpc-url http://localhost:8545
```

### Troubleshooting Deployment

#### Contract Not Found Error

If you see "call to non-contract address" when running the setup script:

1. **Check if Anvil was restarted**: Anvil doesn't persist state. If restarted, contracts are lost.
2. **Redeploy the contract**:
   ```bash
   cd contracts
   export START_CHAIN="Local-Chain-1"
   export CHAIN_ID=31337
   export PRIVATE_KEY="0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
   forge script script/DeployLocal.s.sol:DeployLocal \
       --rpc-url http://localhost:8545 \
       --broadcast \
       --private-key $PRIVATE_KEY \
       --disable-code-size-limit
   ```
3. **Update the address** in `local-telegraph.env` with the new contract address
4. **Re-run the setup script**

#### Contract Size Limit Error

If you see "contract size limit" error during deployment:

```bash
# Add --disable-code-size-limit flag
forge script script/DeployLocal.s.sol:DeployLocal \
    --rpc-url http://localhost:8545 \
    --broadcast \
    --private-key $PRIVATE_KEY \
    --disable-code-size-limit
```

### Script Files

- **`tests/deploy-and-configure.sh`**: Main deployment script that deploys contracts and updates configuration
- **`contracts/script/DeployLocal.s.sol`**: Foundry script for deploying Port contract
- **`contracts/script/SetupPort.s.sol`**: Foundry script for configuring Port contract with TAO tokens and subnet settings
- **`contracts/run-setup.sh`**: Helper script to run SetupPort.s.sol with proper environment setup

### Complete Workflow Example

```bash
# 1. Deploy contracts
./tests/deploy-and-configure.sh

# 2. Configure Port contract (from contracts directory)
cd contracts
./run-setup.sh

# 3. Verify setup
cast call $(grep CONTRACT_ADDRESS ../local-telegraph.env | cut -d'"' -f2) \
    "taoTokenAddress()" \
    --rpc-url http://localhost:8545
```

## Notes

- All tests are run from the `contracts` directory
- The `foundry.toml` configures the source directory as `evm/` and test directory as `tests/`
- Solidity version is set to `0.8.30` in `foundry.toml`
- Tests use `forge-std` for testing utilities
- **Anvil state is ephemeral**: Restarting Anvil will lose all deployed contracts. Redeploy after restart.

