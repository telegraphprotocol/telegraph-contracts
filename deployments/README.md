# Deployment records (MN-159, MN-160)

One JSON file per network (`sepolia.json`, `base-sepolia.json`, `mainnet.json`),
written when a diamond is deployed and committed with the release.

```bash
cd contracts && forge build && cd ..
scripts/mainnet/verify-deployment.sh deployments/sepolia.json
```

checks every address against the chain, and that every facet the diamond's loupe
lists is byte-for-byte a contract compiled from this checkout. Run it from the
commit named in the record.

| Field | Meaning |
|---|---|
| `network`, `chainId`, `rpc` | where it lives (`rpc` is a public endpoint, never a keyed one) |
| `commit` | the git commit the contracts were deployed from |
| `diamond` | the Telegraph diamond |
| `usdc` | settlement USDC (on mainnet, Circle's `0xA0b8…eB48`; the script checks it) |
| `owner` | the diamond's ERC-173 `owner()` (on mainnet: the owner Safe, after the handover) |
| `treasury` | Protocol Treasury (on mainnet: the Treasury multisig) |
| `settlementOracle` | the node key allowed to settle epochs and run the keeper |
| `registrationApprover` | optional: the review pipeline's key that signs registration approvals (omit while approvals are off) |
