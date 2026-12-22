#!/bin/bash

# Script to run SetupPort.s.sol configuration
# This configures the Port contract with TAO tokens, fees, and subnet 34 setup

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# Colors for output
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

echo -e "${BLUE}=== Port Contract Setup ===${NC}"
echo ""

# Get contract address from local-telegraph.env
if [ -f "$PROJECT_ROOT/local-telegraph.env" ]; then
    CONTRACT_ADDRESS=$(grep CONTRACT_ADDRESS "$PROJECT_ROOT/local-telegraph.env" | cut -d'"' -f2)
    if [ -n "$CONTRACT_ADDRESS" ]; then
        echo -e "${GREEN}✓${NC} Found contract address: $CONTRACT_ADDRESS"
        export PORT_ADDRESS="$CONTRACT_ADDRESS"
    else
        echo -e "${YELLOW}⚠${NC} Could not extract CONTRACT_ADDRESS from local-telegraph.env"
        echo "Please set PORT_ADDRESS manually:"
        echo "  export PORT_ADDRESS=<your_contract_address>"
        exit 1
    fi
else
    echo -e "${YELLOW}⚠${NC} local-telegraph.env not found"
    echo "Please set PORT_ADDRESS manually:"
    echo "  export PORT_ADDRESS=<your_contract_address>"
    exit 1
fi

# Set private key (default from deploy script)
export PRIVATE_KEY="${PRIVATE_KEY:-0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80}"

# Optional: Set custom fees (uncomment to override defaults)
# export CROSS_CHAIN_TAO_FEE=10000000000000000  # 0.01 ether
# export SUBNET_INFERENCE_TAO_FEE=1000000000000000000  # 1 ether
# export DEFAULT_TAO_FEE=1000000000000000000  # 1 ether

# Optional: Set distribution contract (defaults to deployer address)
# export DISTRIBUTION_CONTRACT="0x..."

# Optional: Deploy dummy token for subnet 34
# export DEPLOY_DUMMY_TOKEN_SUBNET34=true
# export SUBNET34_TOKEN_FEE=500000000000000000  # 0.5 ether

echo ""
echo -e "${BLUE}Running SetupPort script...${NC}"
echo ""

cd "$SCRIPT_DIR"

forge script script/SetupPort.s.sol:SetupPort \
    --rpc-url http://localhost:8545 \
    --broadcast \
    --private-key "$PRIVATE_KEY" \
    -vvv

echo ""
echo -e "${GREEN}=== Setup Complete ===${NC}"
echo "The Port contract has been configured with:"
echo "  - TAO token deployed and configured"
echo "  - Fee values set"
echo "  - Subnet 34 enabled and configured for bitmind"
echo "  - TAO token allowed for subnets 0, 1, and 34"

