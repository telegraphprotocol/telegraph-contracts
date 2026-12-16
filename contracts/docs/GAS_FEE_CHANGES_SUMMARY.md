# Gas fee and reimbursement changes – summary

> **Retired:** the SubnetFacet path (`outboundSubnetMessage` → `subnetMessage`) described here is gone from
> every deploy and the node no longer serves it. A contract now asks through `JobFacet`: `createJob`,
> `createJobAndPay` or `createJobForMiner` on a canonical intent, and its callback's `subnetMessage` receives
> the intent's processed answer (or `ok = false` with the reason when no miner can answer). See
> `docs/dev-docs/api-reference.md` (JobFacet) and `docs/payments-flow.md`. The rest of this page predates that change.

Short reference for what changed and how important each part is for future work.

---

## What changed (Diamond facets only; Port.sol unchanged)

### 1. Gas reimbursement formula and order (medium importance)

**Before:** Reimbursement used `gasUsed = gasStart - gasleft()` and did: work → gas calc → reimburse → mintReward.

**After:**
- **Formula:** `gasUsed = gasStart - gasleft() + 21000 + msg.data.length * 16`  
  - 21000 = intrinsic gas (not in `gasleft()`).  
  - 16 = gas per calldata byte (also not in `gasleft()`).  
  Without these, nodes were under-reimbursed.
- **Order:** `gasStart` is the very first line (before any storage read). Then: do work → **mintReward(msg.sender)** → gas calc → **reimburse last** (so reimbursement is the last state-changing op).

**Why it matters:** Wrong formula = nodes pay out of pocket. Wrong order = less clear state and possible reentrancy/ordering quirks. Correct order is good practice; formula is important for correct economics.

**Where:** `SubnetFacet.executeInboundSubnetMessage`, `CrossChainFacet.executeInboundMessage`.

---

### 2. TAO “allowed for this subnet” check removed (high importance for UX)

**Before:** `require(allowedSubnetTokens[subnetId][taoTokenAddress], "TAO not allowed for this subnet")` in the subnet inference path. If a subnet had no subnet token, you still had to explicitly allow TAO for that subnet or the tx reverted.

**After:** That require was removed. When there is no subnet token, default TAO fee is used without any per-subnet TAO allow list.

**Why it matters:** Removes a mandatory admin step and avoids failing txs when TAO wasn’t explicitly allowed. Important for default path and for scripts/tests that don’t call `setAllowedSubnetTokens` for TAO.

**Where:** `SubnetFacet.outboundSubnetMessage` (only that one check removed).

---

### 3. Optional gas deposit in `outboundSubnetMessage` (high importance for UX)

**Before:** User had to call `depositGas()` in one tx, then `outboundSubnetMessage()` in another. Two steps, two txs.

**After:** `outboundSubnetMessage` is **payable**. If `msg.value > 0`, that amount is credited to `userGasBalances[msg.sender]` in the same call, so the user can fund gas and send the message in **one tx**. Credited amount is capped: `min(msg.value, block.gaslimit * tx.gasprice)` to limit abuse.

**Why it matters:** One-tx flow is better UX and fewer steps for apps and scripts. No change to existing two-step flow; it still works.

**Where:** `SubnetFacet.outboundSubnetMessage` only (no Port.sol, no GasFacet change).

---

### 4. Cross-chain: ETH only this release (high importance)

**Before:** On destination, `executeInboundMessage` collected `crossChainTaoFee` in TAO from the user (allowance + transferFrom, 50/50 to distribution and reward pool), then `mintReward(node)`, then gas reimbursement from `userGasBalances[sender]`. User had to set TAO allowance for cross-chain.

**After:**
- **No source-chain deposit:** `outboundMessage` remains **not payable** (old logic); no ETH deposit on source.
- **TAO fee and mintReward commented out** in `executeInboundMessage` (not removed; can be re-enabled later). For this release, user only deposits ETH on the destination; no TAO approval or transfer. Node is reimbursed in ETH from `userGasBalances[sender]` on destination only.

**Why it matters:** Cross-chain is ETH-only for this release; no TAO setup required. User deposits ETH on destination and gets the bridge message executed without any TAO approval or transfer.

**Where:** `CrossChainFacet.outboundMessage` (unchanged, not payable), `CrossChainFacet.executeInboundMessage` (TAO fee block and mintReward call commented out).

---

## Importance (for future work)

| Change | Crucial? | Note |
|--------|----------|------|
| Gas formula (21000 + calldata) | **Yes** | Directly affects node reimbursement and correctness. |
| Reorder (mintReward then reimburse last) | **Good practice** | Clear, safe ordering; not a protocol-breaking bug by itself. |
| TAO allowed check removed | **Yes for default path** | Required for “no subnet token → use TAO” without admin setup. |
| Payable outbound + one-tx gas (subnet) | **Yes for UX** | Enables one-tx flow; two-step flow unchanged. |
| Cross-chain ETH only (TAO/mintReward commented out) | **Yes for this release** | User deposits ETH on destination only; no TAO approval/transfer. |

---

## Script / test: two ways to run subnet inference

- **Two-step (original):** `depositGas(amount)` then `outboundSubnetMessage(...)`. Works with both Port and Diamond.
- **One-tx (Diamond):** `outboundSubnetMessage{value: amount}(...)` only. Only for Diamond (payable); Port.sol was not changed.

The subnet inference test script supports both: set `SUBNET_INFERENCE_ONE_TX=1` to use the one-tx flow; otherwise it uses the two-step flow.
