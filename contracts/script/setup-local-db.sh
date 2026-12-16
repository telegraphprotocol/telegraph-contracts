#!/bin/bash
# setup-local-db.sh

echo "Setting up local testnet database configuration..."

cqlsh localhost 9042 <<EOF
USE telegraph;

-- Clear existing networks (optional)
TRUNCATE network;

-- Add local testnet network
INSERT INTO network (id, chainid, chaintype, contractaddress, evmhttpurl, evmwssurl, name) 
VALUES (uuid(), 31337, 'EVM', '0x5FbDB2315678afecb367f032d93F642f64180aa3', 
        'http://localhost:8545',
        'ws://localhost:8545',
        'LOCAL-TESTNET');

-- Verify
SELECT id, name, chainid, contractaddress, evmwssurl FROM network;
EOF

echo "Database configured!"
echo "Note: Update CONTRACT_ADDRESS in .env after deploying the contract"
