# Diamond Proxy Message Flow & Implementation Documentation

> **Retired:** the SubnetFacet path (`outboundSubnetMessage` → `subnetMessage`) described here is gone from
> every deploy and the node no longer serves it. A contract now asks through `JobFacet`: `createJob`,
> `createJobAndPay` or `createJobForMiner` on a canonical intent, and its callback's `subnetMessage` receives
> the intent's processed answer (or `ok = false` with the reason when no miner can answer). See
> `docs/dev-docs/api-reference.md` (JobFacet) and `docs/payments-flow.md`. The rest of this page predates that change.

## Overview

This document describes the message flow implementation for the Diamond Proxy (EIP-2535) implementation of the Telegraph Bridge, including gas reimbursement mechanisms, ERC20 token support (TAO and subnet tokens), reward distribution, and withdrawal systems for both same-chain and cross-chain messages.

## Architecture

The Diamond Proxy implementation splits functionality across multiple facets that share a common storage layout:

- **CrossChainFacet**: Handles cross-chain message flow
- **SubnetFacet**: Handles same-chain subnet message flow
- **GasFacet**: Manages gas deposits and withdrawals
- **FeeFacet**: Configures fee parameters
- **RewardFacet**: Manages reward pool and distribution
- **DiamondStorage**: Shared storage accessed by all facets

## Implementation Details

### 1. Storage Variables

```solidity
// User native balance for gas reimbursement (both same-chain and cross-chain)
mapping(address => uint256) public userGasBalances;

// ERC20 allowances: user => tokenAddress => amount
mapping(address => mapping(address => uint256)) public erc20Allowances;

// Subnet token configuration: subnetId => tokenAddress => isAllowed
mapping(uint256 => mapping(address => bool)) public allowedSubnetTokens;

// Subnet token fees: subnetId => feeAmount
mapping(uint256 => uint256) public subnetTokenFees;

// Subnet token mapping: subnetId => tokenAddress
mapping(uint256 => address) public subnetTokenMapping;

// TAO reward pool (accumulates from fees, used for reward distribution)
uint256 public taoRewardPool;

// Withdrawal system
mapping(address => bool) public withdrawalRequested;
address public withdrawalManager;
```

### 2. Fee Configuration

**Cross-Chain (this release):**
- No fee or deposit on source chain (same as before).
- TAO fee collection and mintReward are commented out in `executeInboundMessage`; only ETH gas reimbursement from `userGasBalances[sender]` on destination. User deposits ETH on destination only; no TAO approval or transfer.

**Subnet Fees:**
- `subnetInferenceTaoFee`: Always collected for subnet messages
- `defaultTaoFee`: Collected if no subnet token is configured
- `subnetTokenFees[subnetId]`: Collected if subnet token is configured (instead of defaultTaoFee)
- All TAO fees split 50/50: 50% to distribution contract, 50% to reward pool
- Subnet token fees go 100% to distribution contract

### 3. Events

- `GasDeposited(address indexed depositor, uint256 amount, uint256 newBalance)`
- `GasReimbursed(address indexed node, uint256 amount, address indexed user, uint256 remainingBalance)`
- `ERC20AllowanceSet(address indexed user, address indexed token, uint256 amount)`
- `SubnetRequestOut(uint256 subnetId, address sender, string endpoint, OnChainData parameters, address callbackContract, uint256 fee, address tokenAddress)`
- `SubnetResponseIn(uint256 id, bool success, OnChainData response, string errorMessage)`
- `BridgeSwapOutData(address sender, address destination, string startChain, string endChain, uint256 transferAmount, address trigger, OnChainData data, address tokenAddress)`
- `BridgeSwapInData(string startChain, address sender, address destination, OnChainData data)`
- `TAOFeeCollected(address indexed user, address indexed tokenAddress, uint256 totalAmount, uint256 toDistribution, uint256 toRewardPool)`
- `SubnetTokenFeeCollected(address indexed user, address indexed tokenAddress, uint256 amount, address indexed distributionContract)`
- `TAORewardDistributed(address indexed signer, uint256 amount, uint256 newRewardPoolBalance)`
- `NativeWithdrawalRequested(address indexed user)`
- `NativeWithdrawalExecuted(address indexed user, uint256 amount, address indexed manager)`
- `WithdrawalManagerSet(address indexed oldManager, address indexed newManager)`

### 4. Key Functions

#### User Functions

- `depositGas(uint256 amount)` - Deposit native tokens to user's gas balance (amount must match msg.value)
- `getUserGasBalance(address user)` - View user's gas balance
- `setERC20Allowance(address tokenAddress, uint256 amount, uint256 subnetId)` - Set ERC20 allowance for subnet/cross-chain messages
- `requestNativeWithdraw()` - Request withdrawal of native tokens
- `outboundMessage(address sender, address destination, OnChainData data, string endChain)` - Send cross-chain message (not payable). No fee or deposit on source; user deposits ETH on destination for gas reimbursement when message is executed.
- `outboundSubnetMessage(uint256 subnetId, string endpoint, OnChainData parameters, address callbackContract)` - Send subnet message (payable). Optional: send ETH in the same call to credit `userGasBalances` (one-tx flow; amount credited is capped by `min(msg.value, block.gaslimit * tx.gasprice)`).

#### Node Functions

- `executeInboundMessage(...)` - Execute cross-chain inbound message. This release: TAO fee and mintReward are **commented out** (re-enable later); only ETH gas reimbursement from `userGasBalances[sender]`. Order: inbound → gas calc → reimburse (last). Gas formula: `gasUsed = gasStart - gasleft() + 21000 + msg.data.length * 16`.
- `executeInboundSubnetMessage(bool success, OnChainData response, string errorMessage, uint8[] sigV, bytes32[] sigR, bytes32[] sigS, bytes32[] hashes)` - Execute subnet inbound message. Gas reimbursement: same formula; order: callback/events → mintReward → gas calc → reimburse (last).
- `validationRead(...)` - Validate if execution will succeed (checks gas balance and allowances)

#### Manager Functions

- `setAllowedSubnetTokens(uint256[] subnetIds, address[] tokenAddresses, bool[] allowed)` - Configure allowed ERC20 tokens per subnet
- `setSubnetTokenFees(uint256[] subnetIds, uint256[] fees)` - Set subnet token fees
- `setSubnetTokenMapping(uint256[] subnetIds, address[] tokenAddresses)` - Map subnet tokens to subnets
- `setCrossChainTaoFee(uint256)` - Set cross-chain TAO fee
- `setSubnetInferenceTaoFee(uint256)` - Set subnet inference TAO fee
- `setDefaultTaoFee(uint256)` - Set default TAO fee (used when no subnet token)
- `setWithdrawalManager(address manager)` - Set withdrawal manager address
- `executeNativeWithdraw(address user)` - Execute native token withdrawal (owner only)
- `fundRewardPool(uint256 amount)` - Fund the TAO reward pool (owner only, requires auth)

### Gas reimbursement (this release)

- **Formula:** `gasUsed = gasStart - gasleft() + 21000 + msg.data.length * 16` (intrinsic 21000 and calldata 16 gas/byte are not included in `gasleft()`). Reimbursement = `gasUsed * tx.gasprice` from `userGasBalances[sender]` to the executing node.
- **Order:** In both `executeInboundMessage` and `executeInboundSubnetMessage`, `gasStart` is the first line; then all work (callback, TAO fee collection for cross-chain); then **mintReward(msg.sender)**; then gas calculation and reimbursement transfer as the **last** state-changing operation.
- **Optional one-tx gas funding:** Users can call `outboundSubnetMessage` with `msg.value` to credit gas in the same tx (no separate `depositGas` first). Credited amount is capped by `min(msg.value, block.gaslimit * tx.gasprice)`.

---

## Message Flow Diagrams

### Same-Chain (Subnet) Message Flow

```
┌─────────────────────────────────────────────────────────────────┐
│                    SAME-CHAIN MESSAGE FLOW                      │
│                    (Subnet Messages)                            │
└─────────────────────────────────────────────────────────────────┘

PREPARATION PHASE:
──────────────────

1. USER → setERC20Allowance(tokenAddress, amount, subnetId)
   └─ Validates token is allowed for subnet
   └─ Validates user has approved contract to spend tokens
   └─ Records allowance in erc20Allowances[user][tokenAddress]
   └─ Emits: ERC20AllowanceSet

2. USER → depositGas(nativeAmount)
   └─ Requires: msg.value == amount
   └─ Adds to userGasBalances[user]
   └─ Emits: GasDeposited

SENDING PHASE:
──────────────

3. USER → outboundSubnetMessage(
            subnetId,
            endpoint,
            parameters,
            callbackContract
          )  [optional: send ETH as msg.value for one-tx gas funding; credited to userGasBalances, capped]
   ├─ If msg.value > 0: credit userGasBalances[msg.sender] += min(msg.value, block.gaslimit * tx.gasprice)
   ├─ Validates: no withdrawal requested
   ├─ Validates: endpoint length, callback contract exists
   ├─ TAO allowed check for subnet removed: default TAO fee works when subnet token is not set without explicit allow per subnet
   │
   ├─ STEP 1: Always collect subnetInferenceTaoFee
   │  ├─ Transfers TAO from user to Diamond
   │  ├─ Split 50/50:
   │  │  ├─ 50% → distributionContract
   │  │  └─ 50% → taoRewardPool
   │  └─ Emits: TAOFeeCollected
   │
   ├─ STEP 2: Check if subnet token is configured
   │  │
   │  ├─ IF subnetTokenMapping[subnetId] != address(0):
   │  │  ├─ Collect subnetTokenFees[subnetId]
   │  │  ├─ Transfer subnet token to distributionContract (100%)
   │  │  └─ Emits: SubnetTokenFeeCollected
   │  │
   │  └─ ELSE:
   │     ├─ Collect defaultTaoFee
   │     ├─ Split 50/50:
   │     │  ├─ 50% → distributionContract
   │     │  └─ 50% → taoRewardPool
   │     └─ Emits: TAOFeeCollected
   │
   ├─ Stores SubnetRequest
   └─ Emits: SubnetRequestOut

EXECUTION PHASE:
────────────────

4. NODE → executeInboundSubnetMessage(
            success,
            response,
            errorMessage,
            sigV, sigR, sigS,
            hashes
          )
   ├─ Validates signatures (EIP-7950 with chain ID)
   ├─ Tracks gas usage: gasStart = gasleft()
   ├─ Calls: callbackContract.subnetMessage(id, success, response, errorMessage)
   ├─ Calculates gas cost: (gasStart - gasleft()) * tx.gasprice
   ├─ Validates: userGasBalances[sender] >= gasCost
   ├─ Reimburses node: Address.sendValue(node, gasCost)
   ├─ Updates: userGasBalances[sender] -= gasCost
   ├─ Emits: GasReimbursed
   ├─ Calls: mintReward(node)
   │  ├─ Requires: taoRewardPool >= transactionReward
   │  ├─ Transfers 50% of transactionReward to node
   │  ├─ Updates rewardsPerShare with remaining 50%
   │  └─ Emits: TAORewardDistributed
   └─ Emits: SubnetResponseIn
```

### Cross-Chain Message Flow

```
┌─────────────────────────────────────────────────────────────────┐
│                  CROSS-CHAIN MESSAGE FLOW                       │
└─────────────────────────────────────────────────────────────────┘

PREPARATION PHASE (Destination Chain):
──────────────────────────────────────

1. USER → setERC20Allowance(taoTokenAddress, amount, 0)
   └─ subnetId = 0 for cross-chain
   └─ Validates TAO token is allowed
   └─ Records allowance in erc20Allowances[user][taoTokenAddress]
   └─ Emits: ERC20AllowanceSet

2. USER → depositGas(amount)
   └─ Requires: msg.value == amount
   └─ Adds to userGasBalances[user]
   └─ Emits: GasDeposited
   └─ User must have sufficient balance for:
      • Gas reimbursement (estimated)
      • TAO fee is paid from allowance (not gas balance)

SENDING PHASE (Source Chain):
──────────────────────────────

3. USER → outboundMessage(
            sender,
            destination,
            data,
            endChain
          )
   └─ NOT payable - no fee on source chain
   └─ Validates: no withdrawal requested
   └─ Validates: array lengths <= 5
   └─ Validates: chain compatibility (mainnet/testnet)
   └─ Stores message in outboundHistory
   └─ Emits: BridgeSwapOutData
   └─ Fee handling moved to destination chain

VALIDATION PHASE (Destination Chain - Optional):
─────────────────────────────────────────────────

4. NODE → validationRead(
            _startChain,
            sender,
            destination,
            data,
            tokenAddress  // Unused for cross-chain
          )
   ├─ Checks: userGasBalances[sender] >= estimatedGasCost
   ├─ (This release: no cross-chain TAO allowance check)
   ├─ Checks: chain compatibility (mainnet/testnet)
   └─ Returns: (success, reason, estimatedGasCost)

EXECUTION PHASE (Destination Chain):
─────────────────────────────────────

5. NODE → executeInboundMessage(
            _startChain,
            sender,
            destination,
            data,
            sigV, sigR, sigS,
            hashes
          )
   ├─ Validates signatures (EIP-7950 with chain ID)
   ├─ Validates chain compatibility (mainnet/testnet)
   ├─ Tracks gas usage: gasStart = gasleft()
   ├─ Calls: inboundMessage(...)
   │  └─ Calls: destination.portMessage(sender, data, _startChain)
   ├─ (This release: TAO fee collection and mintReward commented out; re-enable later)
   ├─ Calculates: gasUsed = gasStart - gasleft() + 21000 + msg.data.length * 16
   ├─ gasCost = gasUsed * tx.gasprice
   ├─ Validates: userGasBalances[sender] >= gasCost
   ├─ Updates: userGasBalances[sender] -= gasCost
   ├─ Reimburses node: Address.sendValue(node, gasCost)
   ├─ Emits: GasReimbursed
   └─ Emits: BridgeSwapInData
```

### Reward Pool Flow

```
┌─────────────────────────────────────────────────────────────────┐
│                    REWARD POOL FLOW                            │
└─────────────────────────────────────────────────────────────────┘

POOL FUNDING:
─────────────

1. OWNER → fundRewardPool(amount)
   ├─ Requires: authorization + owner check
   ├─ Transfers TAO tokens from owner to Diamond
   ├─ Updates: taoRewardPool += amount
   └─ Emits: RewardPoolFunded

POOL ACCUMULATION:
──────────────────

2. Fee Collection (automatic):
   ├─ (This release: cross-chain does not collect TAO; no addition to pool from cross-chain fee)
   ├─ Subnet: 50% of subnetInferenceTaoFee → taoRewardPool
   └─ Subnet: 50% of defaultTaoFee → taoRewardPool (if no subnet token)

REWARD DISTRIBUTION:
────────────────────

3. mintReward(node) called after message execution:
   ├─ Requires: taoRewardPool >= transactionReward (default: 10 TAO)
   ├─ Deducts: taoRewardPool -= transactionReward
   ├─ Transfers: 50% of transactionReward → node (direct payment)
   ├─ Updates: rewardsPerShare += (50% of transactionReward / totalSigners)
   ├─ Updates: lastRewardsPerShare[node] = rewardsPerShare
   └─ Emits: TAORewardDistributed

4. SIGNER → claimReward()
   ├─ Calculates: unclaimedRewards = rewardsPerShare - lastRewardsPerShare[signer]
   ├─ Requires: unclaimedRewards > 0
   ├─ Requires: taoRewardPool >= unclaimedRewards
   ├─ Transfers: unclaimedRewards → signer
   ├─ Updates: taoRewardPool -= unclaimedRewards
   └─ Emits: TAORewardClaimed
```

---

## User Interaction Guide

### For Same-Chain (Subnet) Messages

1. **Set ERC20 Allowance (for TAO and/or subnet token):**

   ```solidity
   // First, approve the Diamond contract to spend tokens
   IERC20(taoTokenAddress).approve(diamondAddress, amount);
   IERC20(subnetTokenAddress).approve(diamondAddress, amount); // If using subnet token
   
   // Then, record the allowance in the contract
   diamond.setERC20Allowance(taoTokenAddress, amount, subnetId);
   diamond.setERC20Allowance(subnetTokenAddress, amount, subnetId); // If using subnet token
   ```

2. **Deposit Native Tokens (for gas reimbursement):**

   ```solidity
   diamond.depositGas{value: nativeAmount}(nativeAmount);
   ```

3. **Send Subnet Message:**
   ```solidity
   // NOT payable - fees are ERC20 tokens
   diamond.outboundSubnetMessage(
       subnetId,
       endpoint,
       parameters,
       callbackContract
   );
   // Automatically collects:
   // - subnetInferenceTaoFee (always)
   // - subnetTokenFee OR defaultTaoFee (depending on configuration)
   ```

### For Cross-Chain Messages (this release: ETH only, no TAO)

1. **On Destination Chain - Deposit Native Tokens:**

   ```solidity
   // User must deposit enough for gas reimbursement when message is executed on destination
   diamond.depositGas{value: nativeAmount}(nativeAmount);
   ```

2. **On Source Chain - Send Cross-Chain Message:**

   ```solidity
   // Not payable; no deposit on source
   diamond.outboundMessage(sender, destination, data, endChain);
   ```

   **Note:** This release: no TAO fee or mintReward on cross-chain (commented out); only gas reimbursement (ETH) on destination when the node executes the message. No TAO approval or transfer required.

### Withdrawal Process

1. **Request Withdrawal:**

   ```solidity
   diamond.requestNativeWithdraw();
   // Emits: NativeWithdrawalRequested(user)
   // Blocks outbound messages until withdrawal is executed
   ```

2. **Manager Executes Withdrawal:**
   ```solidity
   // Owner only
   diamond.executeNativeWithdraw(userAddress);
   // Transfers full userGasBalances[user] to user
   // Emits: NativeWithdrawalExecuted(user, amount, manager)
   ```

### Funding Reward Pool

```solidity
// Owner can fund the reward pool to ensure sufficient TAO for rewards
taoToken.mint(owner, 100 ether);
vm.startPrank(owner);
taoToken.approve(diamondAddress, 100 ether);
diamond.fundRewardPool(100 ether);
vm.stopPrank();
```

---

## Node Interaction Guide

### For Same-Chain (Subnet) Messages

1. **Monitor Events:**

   - Listen for `SubnetRequestOut` events
   - Extract `subnetId`, `sender`, `endpoint`, `parameters`, `callbackContract`

2. **Process Request:**

   - Perform off-chain computation/inference
   - Prepare response data

3. **Execute Inbound Message:**
   ```solidity
   diamond.executeInboundSubnetMessage(
       success,
       response,
       errorMessage,
       sigV, sigR, sigS,
       hashes
   );
   ```
   - Node is automatically reimbursed for gas spent
   - Node receives reward from taoRewardPool (if pool has sufficient TAO)
   - Transaction fails if user's gas balance is insufficient

### For Cross-Chain Messages

1. **Monitor Events:**

   - Listen for `BridgeSwapOutData` events on source chain
   - Extract message details

2. **Validate Before Execution (Optional but Recommended):**

   ```solidity
   (bool success, string memory reason, uint256 estimatedCost) =
       diamond.validationRead(
           _startChain,
           sender,
           destination,
           data,
           tokenAddress  // Unused for cross-chain
       );
   ```

   - Checks: user balance >= estimated gas cost
   - Checks: user has sufficient TAO allowance
   - Returns `false` with reason if execution will fail
   - Helps avoid wasting gas on failed transactions

3. **Execute Inbound Message:**
   ```solidity
   diamond.executeInboundMessage(
       _startChain,
       sender,
       destination,
       data,
       sigV, sigR, sigS,
       hashes
   );
   ```
   - Node is automatically reimbursed for gas spent
   - TAO fee is collected from user's allowance
   - Node receives reward from taoRewardPool (if pool has sufficient TAO)
   - Transaction fails if user's balance/allowance is insufficient

---

## Key Features

### Gas Reimbursement

- **100% Reimbursement:** Nodes receive 100% of the gas they spend executing messages
- **User-Specific Balances:** Each user maintains their own gas balance (`userGasBalances[user]`)
- **Automatic Deduction:** Gas cost is automatically deducted from user's balance
- **Fail-Safe:** Transaction fails if user's balance is insufficient
- **Tracked First:** Gas usage tracked at function start (before validations)

### TAO Fee System

**Cross-Chain (this release):**
- TAO fee and mintReward commented out; only ETH (gas deposit on destination, reimbursed to node on execute). No TAO approval/transfer.

**Subnet:**
- `subnetInferenceTaoFee`: Always collected, split 50/50
- `defaultTaoFee`: Collected if no subnet token configured, split 50/50
- All TAO fees go through the same 50/50 split mechanism

### Subnet Token Fee System

- **Optional:** Subnet tokens are optional per subnet
- **Configuration:** Manager sets `subnetTokenMapping[subnetId]` and `subnetTokenFees[subnetId]`
- **100% to Distribution:** Subnet token fees go 100% to distribution contract (not split)
- **Alternative to defaultTaoFee:** If subnet token is configured, it replaces defaultTaoFee

### Reward Distribution System

- **Pool-Based:** Rewards come from `taoRewardPool` (not minted)
- **Automatic Distribution:** `mintReward()` called after each message execution
- **Split Distribution:**
  - 50% of `transactionReward` → node (direct payment)
  - 50% of `transactionReward` → `rewardsPerShare` (distributed to all signers)
- **Pool Funding:** Owners can fund pool via `fundRewardPool()`
- **Claim Mechanism:** Signers can claim accumulated rewards via `claimReward()`
- **Requirement:** Pool must have at least `transactionReward` (default: 10 TAO) for distribution

### Withdrawal System

- **Two-Step Process:** User requests → Owner executes
- **Access Control:** Only the diamond's owner executes a withdrawal
- **Full Balance Withdrawal:** Owner withdraws user's full gas balance
- **Blocks Outbound:** Users cannot send outbound messages while withdrawal is requested
- **Event Tracking:** All withdrawal requests and executions are logged

### Security Features

- **Reentrancy Protection:** All functions handling native tokens use `nonReentrant` modifier
- **Safe Transfers:** All native transfers use `Address.sendValue()` from OpenZeppelin
- **Access Control:** One ERC-173 owner (`owner()`), a Safe on mainnet
- **Signature Verification:** EIP-7950 compliant with chain ID in hash
- **Validation Function:** Nodes can pre-validate transactions before execution
- **Withdrawal Blocking:** Prevents outbound messages during withdrawal requests

---

## Manager Configuration

### Setting Allowed ERC20 Tokens

```solidity
uint256[] memory subnetIds = [0, 1, 2];
address[] memory tokenAddresses = [taoToken, subnetToken1, subnetToken2];
bool[] memory allowed = [true, true, true];
diamond.setAllowedSubnetTokens(subnetIds, tokenAddresses, allowed);
```

### Setting Subnet Token Fees

```solidity
uint256[] memory subnetIds = [1, 2];
uint256[] memory fees = [100 * 10**18, 50 * 10**18];  // 100 and 50 tokens
diamond.setSubnetTokenFees(subnetIds, fees);
```

### Setting Subnet Token Mapping

```solidity
uint256[] memory subnetIds = [1, 2];
address[] memory tokenAddresses = [subnetToken1, subnetToken2];
diamond.setSubnetTokenMapping(subnetIds, tokenAddresses);
```

### Setting TAO Fees

```solidity
// Cross-chain fee
diamond.setCrossChainTaoFee(0.01 ether);

// Subnet inference fee
diamond.setSubnetInferenceTaoFee(0.05 ether);

// Default fee (used when no subnet token)
diamond.setDefaultTaoFee(0.02 ether);
```

### Setting Withdrawal Manager

```solidity
diamond.setWithdrawalManager(managerAddress);
// Withdrawals are executed by the diamond's owner
```

### Funding Reward Pool

```solidity
// Owner can fund the pool to ensure sufficient TAO for rewards
taoToken.mint(owner, 100 ether);
vm.startPrank(owner);
taoToken.approve(diamondAddress, 100 ether);
diamond.fundRewardPool(100 ether);
vm.stopPrank();
```

---

## Important Notes

1. **Native Fee Handling:**

   - **Same-chain:** No native fee - all fees are ERC20 tokens (TAO or subnet tokens)
   - **Cross-chain:**
     - **Source chain:** No fee - `outboundMessage` is NOT payable
     - **Destination chain:** User deposits via `depositGas(amount)` → `userGasBalances[user]`
     - **Destination chain:** Gas reimbursement comes from user's `userGasBalances` on destination chain
     - **Destination chain:** TAO fee comes from user's `erc20Allowances` (not gas balance)

2. **ERC20 Fee Handling:**

   - **Cross-chain:** TAO fee collected on destination chain from user's allowance
   - **Subnet:** 
     - Always: `subnetInferenceTaoFee` (TAO)
     - Then: Either `subnetTokenFees[subnetId]` (subnet token) OR `defaultTaoFee` (TAO)
   - All TAO fees split 50/50: distribution contract + reward pool
   - Subnet token fees go 100% to distribution contract

3. **Reward Pool Management:**

   - Pool accumulates from 50% of all TAO fees
   - Pool must have at least `transactionReward` (default: 10 TAO) for `mintReward()` to work
   - Owners can fund pool directly via `fundRewardPool()`
   - Rewards distributed: 50% direct to node, 50% to `rewardsPerShare` for all signers

4. **Gas Reimbursement:**

   - Calculated as: `(gasStart - gasleft()) * tx.gasprice`
   - `gasStart` is tracked at the very first line of execution function
   - Includes gas for callback execution and all contract operations
   - Transaction fails if user balance is insufficient
   - **100% reimbursement** - nodes receive full gas cost

5. **Validation Function:**

   - Returns `false` with specific reason if validation fails
   - **Cross-chain:** Checks gas balance and TAO allowance
   - **Same-chain:** Checks gas balance, ERC20 allowance, ERC20 balance, token configuration
   - Helps nodes avoid failed transactions

6. **Access Control:**

   - One ERC-173 owner (`owner()`) for all access control, with a two-step transfer
   - Withdrawal execution requires the owner
   - `fundRewardPool()` requires the owner

7. **Signature Verification:**

   - EIP-7950 compliant: Chain ID included in hash
   - Requires signer threshold to be met (based on signer time sum)
   - Prevents replay attacks via `usedHashes` mapping
   - Prevents double-signing via `signHistory` mapping

8. **Diamond Proxy Architecture:**

   - All facets share `DiamondStorage.AppStorage`
   - Function calls routed via Diamond proxy fallback
   - Facets use `delegatecall` to execute in proxy context
   - Storage layout preserved across all facets

---

## Testing

All functionality has been tested with 113 passing tests in `DiamondIntegration.t.sol`:

- **Owner & Configuration**: 15 tests
- **Signer Management**: 12 tests
- **Cross-Chain Operations**: 8 tests
- **Subnet Operations**: 10 tests
- **Fee Collection**: 5 tests
- **Reward System**: 13 tests (including `fundRewardPool` tests)
- **TAO Token Management**: 3 tests
- **View Functions**: 3 tests
- **Withdrawal Requests**: 6 tests
- **Node Time Threshold**: 4 tests
- **ERC20 Token**: 6 tests
- **Signature Verification**: 7 tests
- **Diamond-Specific**: 5 tests
- **Additional Integration/Edge Cases**: 20 tests

---

## Version Information

- **Solidity Version:** 0.8.30
- **OpenZeppelin Contracts:** v5.5.0 (ReentrancyGuard, Address only)
- **Access Control:** One ERC-173 owner (LibDiamond), a Safe on mainnet
- **Diamond Standard:** EIP-2535
- **Signature Standard:** EIP-7950 (chain ID in hash)
- **Compilation:** Via-IR enabled for stack optimization
- **Last Updated:** December 2024
