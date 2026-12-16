# Diamond Proxy Implementation Guide

> **Retired:** the SubnetFacet path (`outboundSubnetMessage` → `subnetMessage`) described here is gone from
> every deploy and the node no longer serves it. A contract now asks through `JobFacet`: `createJob`,
> `createJobAndPay` or `createJobForMiner` on a canonical intent, and its callback's `subnetMessage` receives
> the intent's processed answer (or `ok = false` with the reason when no miner can answer). See
> `docs/dev-docs/api-reference.md` (JobFacet) and `docs/payments-flow.md`. The rest of this page predates that change.

This guide explains the Diamond Standard (EIP-2535) implementation for the Telegraph Bridge, including architecture, facet interactions, and testing.

## Architecture Overview

The Diamond proxy pattern allows us to split a large contract into multiple smaller "facets" that share a common storage layout. This solves the Ethereum contract size limit while maintaining upgradeability and a unified interface.

### How the Diamond Proxy Works

```
┌─────────────┐
│ User/Contract│
└──────┬──────┘
       │ Function Call
       ▼
┌─────────────────┐
│ Diamond Proxy   │
│ (Fallback)      │
└──────┬──────────┘
       │ Lookup Selector
       ▼
┌──────────────────────┐
│ Selector to Facet Map│
│ (LibDiamond)         │
└──────┬───────────────┘
       │ Route to Facet
       ▼
┌──────────────┐
│ Target Facet │
│ (delegatecall)│
└──────┬───────┘
       │ Access Storage
       ▼
┌──────────────────┐
│ DiamondStorage   │
│ Library          │
└──────┬───────────┘
       │ Read/Write
       ▼
┌──────────────────┐
│ Shared Storage   │
│ Slot             │
└──────────────────┘
       │
       │ Return Result
       ▼
┌─────────────┐
│ User/Contract│
└─────────────┘
```

### Function Call Flow

```
User
 │
 │ Call function (e.g., fundRewardPool(100))
 ▼
Diamond Proxy
 │
 │ Get facet address for selector
 ▼
LibDiamond
 │
 │ Return facet address
 ▼
Diamond Proxy
 │
 │ delegatecall(function, calldata)
 ▼
Target Facet (RewardFacet)
 │
 │ Access shared storage
 ▼
DiamondStorage
 │
 │ Return/Update data
 ▼
Target Facet
 │
 │ Execute business logic
 │
 │ Return result
 ▼
Diamond Proxy
 │
 │ Return result
 ▼
User
```

### Facet Interaction with Storage

```
┌─────────────────────────────────────────────────────────┐
│                    Facets (Logic)                       │
├─────────────────────────────────────────────────────────┤
│                                                         │
│  ┌──────────────┐  ┌──────────────┐  ┌──────────────┐ │
│  │ AdminFacet   │  │ ERC20Facet   │  │CrossChainFacet│ │
│  │ Auth, Config │  │Token Ops     │  │Cross-Chain   │ │
│  └──────┬───────┘  └──────┬───────┘  └──────┬───────┘ │
│         │                  │                  │         │
│  ┌──────┴───────┐  ┌──────┴───────┐  ┌──────┴───────┐ │
│  │ SubnetFacet  │  │   FeeFacet    │  │  GasFacet    │ │
│  │Subnet Msgs   │  │Fee Management │  │Gas Reimburse │ │
│  └──────┬───────┘  └──────┬───────┘  └──────┬───────┘ │
│         │                  │                  │         │
│  ┌──────┴───────┐  ┌──────┴───────┐  ┌──────┴───────┐ │
│  │RewardFacet   │  │ SignerFacet  │  │  ViewFacet   │ │
│  │Rewards       │  │Signer Mgmt   │  │Read Only     │ │
│  └──────┬───────┘  └──────┬───────┘  └──────┬───────┘ │
│         │                  │                  │         │
└─────────┼──────────────────┼──────────────────┼─────────┘
          │                  │                  │
          │ Read/Write       │ Read/Write       │ Read Only
          │                  │                  │
          └──────────────────┴──────────────────┘
                             │
                             ▼
          ┌──────────────────────────────────┐
          │   DiamondStorage (Shared State)  │
          ├──────────────────────────────────┤
          │                                  │
          │  AppStorage Struct:              │
          │  - Chain configuration          │
          │  - Signers                      │
          │  - Transactions                 │
          │  - Rewards (taoRewardPool)      │
          │  - Auth data                    │
          │  - Gas balances                 │
          │  - Fee mappings                 │
          │  - ...                          │
          │                                  │
          └──────────────────────────────────┘
```

## Facets Overview

### 1. AdminFacet
**Purpose**: The owner (ERC-173), configuration, and admin functions

**Key Functions**:
- `initializeDiamond()` - Initialize Diamond with core parameters
- `owner()`, `pendingOwner()` - The one owner every admin function checks, and the one that may accept
- `transferOwnership(address)` / `acceptOwnership()` - Two-step owner transfer (0 cancels; no renounce)
- `diamondCut(...)` - Upgrade facets (owner only)
- `setChainId(uint256)` - Set chain ID
- `setStartChain(string)` - Set start chain name
- `setChainType(string, bool)` - Configure chain type (mainnet/testnet)
- `setDistributionContract(address)` - Set distribution contract
- `setPriceMapping(string, string, uint256)` - Set price mapping

### 2. ERC20Facet
**Purpose**: ERC20 token functionality

**Key Functions**:
- `name()` - Token name
- `symbol()` - Token symbol
- `decimals()` - Token decimals
- `totalSupply()` - Total supply
- `balanceOf(address)` - Get balance
- `transfer(address, uint256)` - Transfer tokens
- `approve(address, uint256)` - Approve spender
- `allowance(address, address)` - Get allowance
- `transferFrom(address, address, uint256)` - Transfer from
- `increaseAllowance(address, uint256)` - Increase allowance
- `decreaseAllowance(address, uint256)` - Decrease allowance
- `initializeERC20(string, string)` - Initialize ERC20

### 3. CrossChainFacet
**Purpose**: Cross-chain message handling

**This release:** No deposit on source (old logic). TAO fee collection and `mintReward` in `executeInboundMessage` are **commented out** (re-enable later). User deposits ETH on destination only; no TAO approval or transfer.

**Key Functions**:
- `outboundMessage(address, address, OnChainData, string)` - Send cross-chain message (not payable)
- `executeInboundMessage(...)` - Execute inbound message with signatures; TAO fee and mintReward commented out; gas reimbursement from `userGasBalances[sender]` (ETH) only
- Internal: `inboundMessage()` - Process inbound message
- Internal: `mintReward()` - Mint reward to signer from pool (used by subnet path; cross-chain path has it commented out)

### 4. SubnetFacet
**Purpose**: Subnet message handling

**Key Functions**:
- `outboundSubnetMessage(uint256, string, OnChainData, address)` - Send subnet message (payable). Optional: send ETH to credit `userGasBalances` in the same tx (capped by `block.gaslimit * tx.gasprice`). TAO allowed check for subnet removed: default TAO fee works when subnet token is not set.
- `executeInboundSubnetMessage(bool, OnChainData, string, uint8[], bytes32[], bytes32[], bytes32[])` - Execute inbound subnet message. Gas: `gasUsed = gasStart - gasleft() + 21000 + msg.data.length*16`; order: mintReward then gas calc then reimburse last.
- Internal: `mintReward()` - Mint reward to signer

### 5. FeeFacet
**Purpose**: Fee configuration and management

**Key Functions**:
- `setSupportedSubnets(uint256[], bool[])` - Set supported subnets
- `setSubnetTokenFees(uint256[], uint256[])` - Set subnet token fees
- `setCrossChainTaoFee(uint256)` - Set cross-chain TAO fee
- `setSubnetInferenceTaoFee(uint256)` - Set subnet inference TAO fee
- `setDefaultTaoFee(uint256)` - Set default TAO fee
- `setAllowedSubnetTokens(uint256[], address[], bool[])` - Set allowed subnet tokens
- `setSubnetTokenMapping(uint256[], address[])` - Set subnet token mapping
- `setERC20Fees(address[], uint256[])` - Set ERC20 token fees
- `setTAOTokenAddress(address)` - Set TAO token address

### 6. GasFacet
**Purpose**: Gas deposit and reimbursement

**Gas reimbursement (this release):** Reimbursement uses `gasUsed = gasStart - gasleft() + 21000 + msg.data.length * 16`; execution order in inbound functions: mintReward then gas calculation then reimbursement as last state-changing operation. ViewFacet validationRead unchanged.

**Key Functions**:
- `depositGas(uint256)` - Deposit gas for reimbursement
- `getUserGasBalance(address)` - Get user's gas balance
- `setERC20Allowance(address, uint256, uint256)` - Set ERC20 allowance for subnet
- `requestNativeWithdraw()` - Request native token withdrawal
- `executeNativeWithdraw(address)` - Execute withdrawal (owner only)
- `setWithdrawalManager(address)` - Set withdrawal manager
- `setNodeManager(address, address)` - Set node manager for signer

### 7. RewardFacet
**Purpose**: Reward distribution and pool management

**Key Functions**:
- `claimReward()` - Claim TAO rewards (signer only)
- `getUnclaimedRewards(address)` - Get unclaimed rewards for signer
- `updateTokenReward()` - Update token reward (halving mechanism)
- `updateRewardsPerShare(uint256)` - Update rewards per share
- `fundRewardPool(uint256)` - **Fund the reward pool (owner only, requires auth)**

**fundRewardPool Details**:
- Requires caller to be the owner
- Transfers TAO tokens from caller to Diamond contract
- Updates `taoRewardPool` storage variable
- Emits `RewardPoolFunded` event
- Used to ensure sufficient TAO in pool for reward distribution

### 8. SignerFacet
**Purpose**: Signer management

**Key Functions**:
- `superAdminAddSigner(address, string, string)` - Add signer (admin only)
- `superAdminRemoveSigner(address)` - Remove signer (admin only)
- `superAdminEmptySigners()` - Empty all signers (admin only)
- `addSigner(address, string, string)` - Add signer with entry fee
- `removeSigner()` - Remove self as signer
- `getSigners()` - Get list of all signers

### 9. ViewFacet
**Purpose**: Read-only view functions

**Key Functions**:
- `getOutboundTransaction(uint256)` - Get outbound transaction details
- `getInboundTransaction(uint256)` - Get inbound transaction details
- `getSubnetRequest(uint256)` - Get subnet request details
- `determineFeeInCoin(string, string)` - Determine fee in native coin
- `validationRead(address)` - Validation read for gas balance
- `outboundIndex()` - Get outbound transaction index
- `chainId()` - Get chain ID
- `entryFees(address)` - Get entry fee for address
- `isMainnet(string)` - Check if chain is mainnet
- `distributionContract()` - Get distribution contract address
- `priceMapping(string, string)` - Get price mapping
- `isValidSigner(address)` - Check if address is valid signer

### 10. Facet upgrades
`diamondCut(FacetCut[], address, bytes)` is AdminFacet's (owner only); there is no separate DiamondCutFacet.

### 11. DiamondLoupeFacet (Core)
**Purpose**: Facet introspection

**Key Functions**:
- `facets()` - Get all facets
- `facetFunctionSelectors(address)` - Get selectors for facet
- `facetAddresses()` - Get all facet addresses
- `facetAddress(bytes4)` - Get facet for selector

## Storage Architecture

All facets share a single storage layout defined in `DiamondStorage.sol`:

```solidity
struct AppStorage {
    // Core configuration
    string startChain;
    uint256 chainId;
    uint256 nonce;
    uint256 nodeStartTime;
    uint256 lastHalvingTime;
    uint256 transactionReward;
    
    // Signer management
    mapping(address => bool) isValidSigner;
    address[] signersArr;
    mapping(address => Signer) signers;
    mapping(address => uint256) entryFees;
    
    // Reward system
    mapping(uint256 => HalvingIntervals) halvingHistory;
    uint256 totalClaimIntervals;
    uint256 rewardsPerShare;
    mapping(address => uint256) lastRewardsPerShare;
    uint256 taoRewardPool;  // Pool for reward distribution
    
    // Cross-chain transactions
    uint256 outboundIndex;
    mapping(uint256 => OutboundTransactions) outboundHistory;
    
    // Inbound transactions
    uint256 inboundIndex;
    mapping(uint256 => InboundTransactions) inboundHistory;
    
    // Signature and validation
    mapping(uint256 => mapping(address => bool)) signHistory;
    address distributionContract;
    mapping(string => mapping(string => uint256)) priceMapping;
    mapping(bytes32 => bool) usedHashes;
    
    // Retired: the old multi-owner auth struct, kept as a 9-slot gap
    uint256[9] __retiredAuth;
    
    // Chain configuration
    mapping(string => bool) isMainnet;
    
    // Subnet system
    uint256 subnetRequestIndex;
    mapping(uint256 => bool) processedSubnetRequests;
    mapping(uint256 => uint256) subnetTokenFees;
    // ... and more
}
```

## Authorization

One account, the ERC-173 `owner()` (`LibDiamond.contractOwner`), is the only
authority. Every admin function starts with `LibDiamond.enforceIsContractOwner()`
and reverts `"not the owner"` for anyone else. There is no approval step: the
owner calls the function directly. Ownership moves in two steps:
`transferOwnership(newOwner)` from the owner, then `acceptOwnership()` from the new
owner. On mainnet the owner is a Safe.

## Quick Start

### Run All Diamond Tests

```bash
cd contracts
forge test --match-path "tests/Diamond*.t.sol"
```

**Current Status**: 113 tests passing in `DiamondIntegration.t.sol`

### Run Specific Test File

```bash
# Deployment tests
forge test --match-path "tests/DiamondDeployment.t.sol"

# Facet functionality tests
forge test --match-path "tests/DiamondFacetTests.t.sol"

# Storage layout tests
forge test --match-path "tests/DiamondStorageLayout.t.sol"

# Integration tests (113 tests)
forge test --match-path "tests/DiamondIntegration.t.sol"

# Upgrade tests
forge test --match-path "tests/DiamondUpgrade.t.sol"

# Edge case tests
forge test --match-path "tests/DiamondEdgeCases.t.sol"
```

### Run Specific Test Function

```bash
# Run a single test
forge test --match-test "testDeployDiamond"

# Run tests matching a pattern
forge test --match-test "testERC20*"
forge test --match-test "testFundRewardPool*"
```

## Test Files Overview

### 1. DiamondDeployment.t.sol
Tests Diamond deployment and initialization:
- `testDeployDiamond()` - Deploy Diamond with all facets
- `testDiamondInitialization()` - Verify initialization
- `testDiamondInitializationRevertsIfAlreadyInitialized()` - Cannot initialize twice
- `testDiamondFacetsRegistered()` - All facets registered
- `testDiamondLoupeFunctions()` - Diamond Loupe introspection
- `testDiamondOwner()` - Owner is set correctly
- `testERC20Initialization()` - ERC20 name/symbol initialized

### 2. DiamondFacetTests.t.sol
Tests individual facet functionality:
- **ERC20Facet**: `testERC20Name()`, `testERC20Symbol()`, `testERC20Decimals()`, etc.
- **AdminFacet**: `testAuthorizeFunction()`, `testSetDistributionContract()`, etc.
- **GasFacet**: `testDepositGas()`, `testGetUserGasBalance()`
- **FeeFacet**: `testSetSupportedSubnets()`, `testSetCrossChainTaoFee()`
- **ViewFacet**: `testGetOutboundTransaction()`, `testDetermineFeeInCoin()`

### 3. DiamondStorageLayout.t.sol
Tests storage compatibility:
- `testStorageLayoutMatchesDataLayout()` - Verify storage layout
- `testDiamondStorageAccess()` - All storage variables accessible
- `testNoStorageCollisions()` - No overlapping storage slots
- `testStoragePersistence()` - Storage persists across facet calls
- `testERC20StorageInDiamondStorage()` - ERC20 storage works

### 4. DiamondIntegration.t.sol (113 Tests)
Full integration tests covering:

**Owner & Configuration (15 tests)**:
- Authorization flow, multi-signature, expiration, etc.

**Signer Management (12 tests)**:
- Add/remove signers, entry fees, super admin functions, etc.

**Cross-Chain Operations (8 tests)**:
- Outbound/inbound messages, fee collection, gas reimbursement, etc.

**Subnet Operations (10 tests)**:
- Subnet messages, token mapping, withdrawal blocking, etc.

**Fee Collection (5 tests)**:
- TAO fees, ERC20 fees, fee distribution, etc.

**Reward System (13 tests)**:
- `testFundRewardPool()` - Basic funding functionality
- `testFundRewardPoolRequiresAuth()` - Access control
- `testFundRewardPoolRequiresOwner()` - Owner check
- `testFundRewardPoolRequiresTAOTokenSet()` - Validation
- `testFundRewardPoolRequiresAmountGreaterThanZero()` - Validation
- `testFundRewardPoolMultipleFunds()` - Multiple funding
- `testFundRewardPoolEventEmitted()` - Event emission
- `testFundRewardPoolInsufficientBalance()` - Error handling
- `testFundRewardPoolInsufficientAllowance()` - Error handling
- Plus: claim rewards, unclaimed rewards, halving mechanism, etc.

**TAO Token Management (3 tests)**:
- Token address setting, allowance management, etc.

**View Functions (3 tests)**:
- Get transactions, subnet requests, etc.

**Withdrawal Requests (6 tests)**:
- Request/execute withdrawals, manager checks, etc.

**Node Time Threshold (4 tests)**:
- Signer time calculations, threshold checks, etc.

**ERC20 Token (6 tests)**:
- Transfer, approve, allowance operations, etc.

**Signature Verification (7 tests)**:
- Valid signatures, replay prevention, chain ID verification, etc.

**Diamond-Specific (5 tests)**:
- Loupe functions, fallback behavior, etc.

**Additional Integration/Edge Cases (17 tests)**:
- Full flows, multiple users, edge cases, etc.

### 5. DiamondUpgrade.t.sol
Tests facet upgrades:
- `testUpgradeFacetRequiresAuth()` - Upgrade requires authorization
- `testUpgradeFacetPreservesState()` - State preserved after upgrade

### 6. DiamondEdgeCases.t.sol
Edge cases and error handling:
- `testCallNonExistentFunction()` - Non-existent function reverts
- `testZeroAddressHandling()` - Zero address handling
- `testArrayLengthMismatches()` - Array length validation
- `testEventEmission()` - Events emitted correctly

## Example: fundRewardPool Usage

```solidity
// 1. Mint TAO tokens to owner
taoToken.mint(owner, 100 ether);

// 2. Approve Diamond to spend tokens
vm.startPrank(owner);
taoToken.approve(address(diamond), 100 ether);

// 3. Fund the reward pool (as the owner)
callDiamondFunction("fundRewardPool(uint256)", abi.encode(20 ether));


vm.stopPrank();
```

## Test Options

### Verbosity Levels

```bash
# Minimal output
forge test --match-path "tests/Diamond*.t.sol"

# Verbose (show test names)
forge test --match-path "tests/Diamond*.t.sol" -v

# Very verbose (show logs)
forge test --match-path "tests/Diamond*.t.sol" -vv

# Very very verbose (show traces)
forge test --match-path "tests/Diamond*.t.sol" -vvv

# Very very very verbose (show everything)
forge test --match-path "tests/Diamond*.t.sol" -vvvv
```

### Gas Reporting

```bash
# Show gas report for all Diamond tests
forge test --match-path "tests/Diamond*.t.sol" --gas-report
```

### Coverage

```bash
# Generate coverage report
forge coverage --match-path "tests/Diamond*.t.sol"
```

### Run Tests in Parallel

```bash
# Run tests in parallel (faster)
forge test --match-path "tests/Diamond*.t.sol" --parallel
```

## Example Test Runs

### Run All Tests with Gas Report

```bash
cd contracts
forge test --match-path "tests/Diamond*.t.sol" --gas-report -vv
```

### Run Only Deployment Tests

```bash
cd contracts
forge test --match-path "tests/DiamondDeployment.t.sol" -vv
```

### Run Specific Test with Full Trace

```bash
cd contracts
forge test --match-test "testDeployDiamond" -vvvv
```

### Run Integration Tests Only

```bash
cd contracts
forge test --match-path "tests/DiamondIntegration.t.sol" -vv
```

### Run fundRewardPool Tests

```bash
cd contracts
forge test --match-test "testFundRewardPool*" -vv
```

## Troubleshooting

### Tests Failing

1. **Check compilation errors:**
   ```bash
   forge build
   ```

2. **Run with verbose output to see errors:**
   ```bash
   forge test --match-path "tests/Diamond*.t.sol" -vvv
   ```

3. **Check if Diamond is properly initialized:**
   - Ensure `initializeDiamond()` is called in `setUp()`
   - Verify all facets are deployed and registered

### Common Issues

1. **"Function does not exist" error:**
   - Check if facet is registered in Diamond
   - Verify function selector is correct
   - Ensure function selector is added to DiamondTestHelper

2. **"not the owner" error:**
   - Call protected functions from the diamond's `owner()`

3. **Storage access errors:**
   - Verify DiamondStorage is used correctly
   - Check storage slot positions match DataLayout
   - Ensure all facets use `DiamondStorage.getStorage()`

4. **"Insufficient TAO in reward pool" error:**
   - Use `fundRewardPool()` to add TAO tokens to the pool
   - Ensure pool has at least `transactionReward` amount (default: 10 TAO)
   - Check that TAO token address is set correctly

## Test Helper

The `DiamondTestHelper.sol` contract provides utilities:
- `deployAllFacets()` - Deploy all facet contracts
- `deployDiamond()` - Deploy Diamond with facets
- `initializeDiamond()` - Initialize Diamond
- `getFacetAddress()` - Get facet address for function selector
- `verifyFacetRegistered()` - Verify facet is registered
- `getRewardSelectors()` - Get all RewardFacet selectors (including `fundRewardPool`)

## Key Design Decisions

1. **Shared Storage**: All facets share `DiamondStorage.AppStorage` to maintain state consistency
2. **Authorization Pattern**: One ERC-173 owner (a Safe on mainnet), two-step ownership transfer
3. **Reward Pool Management**: `fundRewardPool()` allows owners to directly fund the pool for reward distribution
4. **Signature Verification**: EIP-7950 compliant with chain ID in hash
5. **Gas Reimbursement**: Users deposit gas, nodes are reimbursed on message execution
6. **Fee Distribution**: 50% to distribution contract, 50% to reward pool

## Next Steps

After running tests:
1. Review test coverage with `forge coverage`
2. Compare gas costs with old PortContract tests
3. Verify all facets work correctly
4. Test upgrade scenarios
5. Run integration tests with real scenarios
6. Monitor reward pool balance and fund as needed using `fundRewardPool()`
