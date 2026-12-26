# Audit guide: Telegraph contracts

For the Telegraph hackathon, Season II Part 2, Smart Contract Security challenge.
It is for everyone: first-time auditors and experienced security researchers.

**Every method here is optional.** Use what helps you. A finding is judged on whether it is real and
reproducible, not on which tool found it.

Commands marked **verified** were run on this repository at the commit named in [SECURITY.md](SECURITY.md)
(Linux, Foundry 1.10.1, Solidity 0.8.30). Anything marked **not verified here** was not run; the install
line or command is the tool's own and may need small changes.

## Contents

1. [Scope and authorised environments](#1-scope-and-authorised-environments)
2. [Quick start](#2-quick-start)
3. [The protocol in one page](#3-the-protocol-in-one-page)
4. [Security properties to attack](#4-security-properties-to-attack)
5. [Methods](#5-methods)
   1. [Manual code and architecture review](#51-manual-code-and-architecture-review)
   2. [Static analysis](#52-static-analysis)
   3. [Unit and integration tests, and writing a PoC](#53-unit-and-integration-tests-and-writing-a-poc)
   4. [Fuzzing and stateful invariant testing](#54-fuzzing-and-stateful-invariant-testing)
   5. [Formal verification and symbolic execution](#55-formal-verification-and-symbolic-execution)
   6. [Differential and mutation testing](#56-differential-and-mutation-testing)
   7. [Local fork testing](#57-local-fork-testing)
   8. [AI-assisted auditing](#58-ai-assisted-auditing)
6. [Submitting a finding](#6-submitting-a-finding)
7. [How winners are determined](#7-how-winners-are-determined)
8. [Files added for this guide](#8-files-added-for-this-guide)

---

## 1. Scope and authorised environments

Copied from [SECURITY.md](SECURITY.md). If the two ever differ, SECURITY.md wins.

| In scope | |
|---|---|
| Source | `contracts/evm/**` at release tag `season2-part2-fix1` (contracts at commit `8162ff3`; Telegraph monorepo `ab23231f`). Reports against older commits are checked against this tag first. |
| Deployment | the Ethereum Sepolia diamond `0x72a70e949362670Bf8bceAd24eFC5b8f950aa08b` and the facets listed in `deployments/sepolia.json` |

Out of scope: `contracts/script` and `contracts/tests` (tooling), `contracts/lib` (forge-std, OpenZeppelin),
code under `contracts/evm` that the deployment does not use (`evm/test/`, `evm/examples/`, `Port.sol`,
`PortToken.sol`, `Proxy.sol`, `ProxyDataBuilder.sol`, and facets not listed in `deployments/sepolia.json`),
the off-chain node, websites and third-party services, issues that need the owner or another privileged
key to act against the protocol, gas-only optimisations, and anything already listed in
`docs/ops/contracts.md` as a known limit.

**Where you may test**

- On your own machine: a local chain (`anvil`) or a local fork (`anvil --fork-url <Sepolia RPC>`,
  `forge test --fork-url <Sepolia RPC>`).
- Read-only calls to a public Sepolia RPC (`cast call`, `cast code`).

**Where you may not test**

- Do not send any transaction to the live Sepolia diamond or to any Telegraph server, node or website.
- Do not disrupt the testnet for others, do not access data that is not yours, and stop once the issue is shown.
- Do not test other people's infrastructure (RPC providers, hosted tools, third-party services).

A fork keeps all writes in your own memory, so an attack you run on a fork cannot reach the real chain.

---

## 2. Quick start

```bash
# 1. Foundry (needs git and curl). This guide was run with forge 1.10.1.
curl -L https://foundry.paradigm.xyz | bash
foundryup

# 2. The code, with its two submodules (forge-std, OpenZeppelin)
git clone --recursive https://github.com/telegraphprotocol/telegraph-contracts
cd telegraph-contracts/contracts

# 3. Build and test (Solidity 0.8.30, via-IR, evm_version = prague)
forge build        # first build is slow: allow about 6 minutes and 8 GB of RAM
forge test
```

**Verified:** `forge test` on the repository as cloned (before the files in section 8 were added) ends with
`Ran 73 test suites in 20.22s (80.52s CPU time): 1006 tests passed, 0 failed, 1 skipped (1007 total tests)`
The build was incremental here; a cold build takes much longer.

Layout you will use most:

| Path | What |
|---|---|
| `contracts/evm/facets/` | the 20 deployed facets (plus a few that are not routed on mainnet) |
| `contracts/evm/facets/core/` | `Diamond.sol` (the proxy), `DiamondLoupeFacet.sol`, `DiamondABI.sol` |
| `contracts/evm/libraries/` | storage layouts (`Lib*.sol`) and the logic facets call (`Lib*Ops.sol`) |
| `contracts/tests/` | Foundry tests; `tests/adversarial/` has attacker-style tests and a stateful invariant test |
| `pkg/*/testvectors/` | hash and proof vectors shared with the node's Go code; the tests read them |
| `docs/ops/contracts.md` | every setting, who may change it, and the launch values |
| `deployments/sepolia.json` | the live testnet record |

---

## 3. The protocol in one page

Telegraph pays for AI answers in USDC. Users and agents deposit USDC into an escrow. An off-chain node
serves requests and charges against that escrow. Once per epoch the node posts one signed settlement
(`submitEpoch`) that carries a Merkle-sum root of everything charged and credited. Money moves only after
that root **activates**, which takes a delay during which the owner or the guardian can veto it and anyone
can send a fraud proof.

**One diamond (EIP-2535).** `Diamond.sol` has no logic. Its `fallback()` looks up `msg.sig` in a selector
table and `delegatecall`s the facet. State lives in the diamond. Every library keeps its state in its own
storage slot, named `keccak256("telegraph.<name>.v1")` (and `"diamond.telegraph.port.storage"` for
`DiamondStorage.AppStorage`). Facets must never declare their own state variables.

**Roles** (from `docs/ops/contracts.md`, section "1. Ownership and roles", and the code):

| Role | Read with | Can do | Cannot do |
|---|---|---|---|
| Owner (ERC-173, two-step handover, no renounce) | `owner()` | `diamondCut`, every setter, vetoes, `setPaused`, `rescueERC20`, `emergencyWithdraw` (unbounded, documented) | n/a |
| Settlement oracle (the node key) | `settlementOracle()` | `submitEpoch`, resolve and fail jobs, propose and activate roots | act while paused; settle faster than `minBlockSpacing` |
| Volume oracle | `volumeOracle()` | push intent volumes (demand pricing) | settle |
| Ledger guardian (the watcher key) | `ledgerGuardian()` | `guardianHalt()`: veto every pending root and pause | unpause, spend, change anything else |
| Treasury | `getTreasury()` | `claimProtocolFees()` pays only it | n/a |
| Anyone | n/a | deposit, request and execute own withdrawal, `activateLedger`, claim against live roots, challenge a pending root, register as miner (with bond) | n/a |

**Where the USDC is**

1. Escrow: `LedgerFacet.depositUSDC` / `depositUSDCFor` (booked in `LibLedger.Account`).
2. Job budgets: `JobFacet.createJob*` locks a budget until resolve, fail or cancel.
3. Bonds: miner, adapter, contributor and intent bonds (`LibMinerBond`, `LibEntityBondOps`, `EscrowBondFacet`).
4. Revenue pools and entitlements: after a ledger root activates, `LibRevenue.split` divides the epoch revenue;
   miners, evaluators and the Treasury claim with Merkle proofs (`EntitlementFacet`).
5. Protocol fees owed to the Treasury (`LibProtocolFees`).

**Ledger root life cycle** (`LibLedger.sol`, `LibLedgerOps.sol`, `LibLedgerActivationOps.sol`,
`LedgerChallengeFacet.sol`):

```
submitEpoch(header)  ->  accept into ring (16 slots)  ->  wait activation delay
      |                                                       |
      | owner/guardian veto, or fraud proof                   | activateLedger(seq) (anyone)
      v                                                       v
   root vetoed + diamond paused                    totals checked, revenue split, money moves
```

Withdrawals: `requestWithdraw` -> a root with a cutoff at least 30 minutes after the request activates ->
`executeWithdraw(seq, proofs)` pays `min(request, balance)`. If the node is dead, `executeWithdrawFallback`
works after `fallbackDelay()`.

**Launch settings that matter for an audit** (all in `docs/ops/contracts.md`): BLS bypass is on
(the node key alone settles, behind the veto window); the Sepolia USDC is a mock anyone can mint; the
Sepolia owner is one EOA (mainnet: a Safe); several values are marked "Ahmad pending" (not final).

---

## 4. Security properties to attack

These are the properties the code and docs say should always hold. A way to break one is a candidate
finding. Each line cites where it comes from. The tests that already check a property are listed so you
can see what is covered and what is not.

| # | Property | Where it comes from | Existing test |
|---|---|---|---|
| P1 | **Solvency:** the diamond's USDC balance is at least `obligations(usdc)` (escrow under the active root, job budgets, queued settlement USDC, unclaimed shares, fees, bonds). | `TreasuryFacet.obligations`, `LibEscrow.usdcObligations`; docs C54 | `tests/adversarial/AdvInvariant.t.sol` `invariant_solvent` |
| P2 | **No over-withdrawal:** for each account, `withdrawn + charged <= deposited + credited`; in aggregate `totalDeposited + credited >= totalWithdrawn + charged`. | `LibLedgerActivationOps._activate` (`FAIL_OVERDRAWN`); `LedgerChallengeFacet.challengeOverdrawn` | `AdvInvariant.t.sol` `invariant_noWithdrawalAboveEntitlement`, `tests/LedgerInvariant.t.sol` |
| P3 | **Claims are bounded:** claimed miner and evaluator amounts never exceed their class totals, and totals never exceed what was split. | `EntitlementFacet`, `LibRevenue` | `AdvInvariant.t.sol` `invariant_classBounds` |
| P4 | **Roots only move forward:** an activating root must be newer than the active one and may not lower `charged`, `credited` or `cutoff`. | `LibLedgerActivationOps._activate` | `tests/LedgerFacet.t.sol`, `tests/LedgerChallenge.t.sol` |
| P5 | **Activation delay:** a root cannot activate before `acceptedAt + delay`. Off the test chains the delay is at least 6 h, at most 7 days, and at most 15 block spacings (so the 16-slot ring cannot fill). | `EntitlementFacet.setEntitlementActivationDelay`, `LibLedger.requireRingFits` | `tests/ParamBounds.t.sol`, `tests/adversarial/AdvParams.t.sol` |
| P6 | **A veto never undoes an activation:** `isVetoed` is false for the active root and older. A vetoed root can never activate. | `LibLedger.isVetoed` | `tests/LedgerChallenge.t.sol` |
| P7 | **Pause semantics:** while paused, the node-key money paths revert (`submitEpoch`, root proposal and activation, job resolution, escrow bonds). Deposits, withdrawals and claims on live roots still work. Only the owner unpauses; the guardian can only pause. | `LibPause.sol` and its seven `whenNotPaused()` call sites; `LedgerFacet.guardianHalt` | `tests/PrivilegedRoles.t.sol` `test_guardianOrOwnerHalts` |
| P8 | **Access control:** each owner function reverts `not the owner` for anyone else; node-only functions accept only `settlementOracle()` (or the owner where the code says so); the pending owner has no power until `acceptOwnership`. | `LibDiamond.enforceIsContractOwner`; docs section 1 | `tests/PrivilegedRoles.t.sol`, `tests/Ownership.t.sol` |
| P9 | **Owner is never zero:** two-step transfer, no renounce. | `LibDiamond.transferOwnership` / `acceptOwnership` | `tests/Ownership.t.sol` |
| P10 | **Cuts are safe:** `diamondCut` itself can never be removed; a replace needs the new facet to have code; the loupe always matches the selector table. | `LibDiamond.removeFunctions`, `replaceFunctions` | `tests/DiamondEdgeCases.t.sol`, `tests/UpgradeDiamondGuards.t.sol` |
| P11 | **Storage is append-only:** each library layout may only grow at its end, and no facet has its own state. | `StorageLayoutHarness` in `tests/StorageLayout.t.sol`, `tests/storage-layout.json` | `tests/StorageLayout.t.sol`, `tests/DiamondStorageLayout.t.sol` |
| P12 | **Epoch order:** an epoch settles once (`already settled`), only when not paused, only by the settlement oracle (or owner), and not sooner than `minBlockSpacing` after the last block; the state sequence rises by exactly 1. | `LibSettlementOps._open`, `_verify` | `tests/SettlementFacetBLS.t.sol`, `tests/adversarial/AdvSettlement.t.sol`, `AdvEpochId.t.sol` |
| P13 | **Proofs are sound:** a Merkle-sum proof verifies only a real leaf (`index < count`, path length exactly depth x 48 bytes) of that root; absence is proven only by an edge leaf or two neighbours. The tree hashes match the Go node. | `LibLedgerProof.sol` | `tests/LedgerProof.t.sol`, `tests/LedgerVectors.t.sol` |
| P14 | **Withdrawal clamp:** a payout is at most the request and at most the proven balance; a request unlocks only for a root whose cutoff is at least 30 minutes later. | `LibLedgerUserOps.executeWithdraw`, `LibLedger.REQUEST_LAG` | `tests/LedgerFacet.t.sol` |
| P15 | **No false challenge:** a root built by the node's rule cannot be challenged; a valid fraud proof vetoes every pending root and pauses. | `LedgerChallengeFacet` header comment | `tests/LedgerChallenge.t.sol` |
| P16 | **Charge limits:** an agent may be charged at most its limit per root, and all agents at most the charge cap, counted from the newest non-vetoed root. Off the test chains neither may be 0. | `LibLedger.strictLimit`, `LedgerFacet.setLedgerChargeCap`; docs C50, C51 | `tests/adversarial/AdvClaims.t.sol` |
| P17 | **Rescue is bounded:** `rescueERC20` can never move the settlement token or obligated tokens. (`emergencyWithdraw` is unbounded by design; see out of scope.) | `TreasuryFacet.rescueERC20` | `tests/PrivilegedRoles.t.sol`, `tests/RescueValidatorStake.t.sol` |
| P18 | **Bounds on owner setters:** demand multiplier, refund price, job price and the miners' minimum revenue share stay inside `paramBounds()`. | `LibBounds.sol`, `LibParams.check` | `tests/ParamBounds.t.sol`, `tests/adversarial/AdvParams.t.sol` |
| P19 | **Job money:** a job's budget is locked at creation and leaves only by resolve (paid to miners, remainder back), fail or cancel; each at most once. | `JobFacet`, `LibJobOps` | `tests/JobRequests.t.sol`, `tests/JobPaidMiners.t.sol`, `tests/DutyRefunds.t.sol` |
| P20 | **Signature checks:** when BLS bypass is off, an epoch needs a quorum signature over the chained block hash, bound to chain id, diamond and validator set. | `LibSettlementOps._verify`, `LibQuorum`, `BLS.sol` | `tests/BLS*.t.sol`, `tests/SettlementFacetBLS.t.sol` |

Two things to know before you hunt:

- `docs/ops/contracts.md` (C14) says the BLS code is **not independently audited**. It is in scope.
- The owner can drain the diamond with `emergencyWithdraw` (the code says so in plain words). A finding
  that needs the owner key is out of scope; a way for **anyone else** to reach the same result is not.

---

## 5. Methods

### 5.1 Manual code and architecture review

**Why here.** The protocol's risk is in how pieces fit: a diamond (storage and selector routing), a
Merkle-sum escrow with delayed activation, and several roles. Tools find patterns; a person finds broken
assumptions between facets.

**Tools.** An editor with Solidity support, `forge inspect`, `cast`, `grep`.

**Install.** Foundry (section 2). Nothing else.

**How to work through it**

1. Read `docs/ops/contracts.md` sections 1 and 2 (roles, pause and open/closed switches) and section 5 (ledger).
2. Read `Diamond.sol` (60 lines), then `LibDiamond.sol` (cut logic). Ask: can a selector clash, can a cut
   leave a selector pointing at an empty address, can a non-owner reach `diamondCut`?
3. List every external function and who may call it. This is the table you check against P8:

   ```bash
   cd contracts
   forge inspect LedgerFacet methodIdentifiers          # selectors of one facet
   grep -n "enforceIsContractOwner\|msg.sender ==\|require(msg.sender" evm/facets/*.sol
   ```

   **Verified** (the grep runs; it prints one line per owner or sender check, for example
   `evm/facets/TreasuryFacet.sol:141:        LibDiamond.enforceIsContractOwner();`).
4. Follow the money for one request: `depositUSDC` -> `submitEpoch` -> `LibLedgerOps.accept` ->
   `activateLedger` -> `LibLedgerActivationOps._activate` -> `LibRevenue.split` -> `claim*`.
   At every step write down what is counted twice, what is never counted, and what rounds.
5. Check storage: every library has its own slot constant. Look for two libraries sharing a slot, a struct
   that is not at the end of its layout, and `delegatecall` targets that write state directly.
6. Check trust boundaries: what can the node key do alone? what can it do while the veto window runs?
7. Compare the code with its comments. Where a comment says "never" or "always", try to break it.

**Selectors and the loupe.** The loupe (`facets()`, `facetAddresses()`, `facetAddress(bytes4)`,
`facetFunctionSelectors(address)`) is how you see what the live diamond routes:

```bash
export RPC=https://ethereum-sepolia-rpc.publicnode.com        # read-only use
export DIAMOND=0x72a70e949362670Bf8bceAd24eFC5b8f950aa08b
cast call $DIAMOND 'facetAddresses()(address[])' --rpc-url $RPC
cast call $DIAMOND 'facetAddress(bytes4)(address)' $(cast sig 'owner()') --rpc-url $RPC
```

**Verified.** The first call returns 20 addresses; they are exactly the 20 in `deployments/sepolia.json`
(compared as sorted lowercase lists). The second prints `0xDb54B892e82a721827bEB81a7239c20aa02C204C`
(AdminFacet).

**Reproducible example: who can pause?** `SettlementFacet.setPaused` is owner-only; the guardian's
`LedgerFacet.guardianHalt` pauses but cannot unpause. Run the example PoC in section 5.3
(`test_outsiderCannotPause`) and read `tests/PrivilegedRoles.t.sol` `test_guardianOrOwnerHalts`.

**Learn more**

- EIP-2535 Diamonds: https://eips.ethereum.org/EIPS/eip-2535
- EIP-173 ownership: https://eips.ethereum.org/EIPS/eip-173
- Solidity docs: https://docs.soliditylang.org/
- Foundry `forge inspect`: https://getfoundry.sh/forge/reference/forge-inspect

### 5.2 Static analysis

**Why here.** Cheap and fast. Good for missing access checks, unchecked returns, `delegatecall` and
assembly use, and storage-slot mistakes. Expect many false positives on a diamond: facets read state
through libraries, so detectors that look for "uninitialised" or "unused" state often fire without cause.
Treat every result as a lead, not a finding.

**Tools.** Slither; Aderyn.

**Install (user space, no sudo).**

```bash
python3 -m venv ~/.local/share/audit-venv
~/.local/share/audit-venv/bin/pip install slither-analyzer
mkdir -p ~/.local/bin && ln -sf ~/.local/share/audit-venv/bin/slither ~/.local/bin/slither
slither --version
```

**Verified:** `slither --version` prints `0.11.6`.

**Run** (from `contracts/`; Slither calls `forge build` itself, so the first run recompiles everything):

```bash
cd contracts
slither . --filter-paths "lib|tests|script|evm/test|evm/examples" --exclude-dependencies
```

**Verified:** the command above ends with
`INFO:Slither:. analyzed (156 contracts with 102 detectors), 447 result(s) found` and exit code 255
(Slither exits non-zero when it reports anything). The first run rebuilt everything. The hits are mostly
informational (`assembly-usage`, `dead-code`, `naming-conventions`, `unused-return`, `low-level-calls`,
`reentrancy-vulnerabilities` of the benign kind, `missing-zero-address-validation`, `block-timestamp`).
Worth reading by hand: the `delegatecall` in `evm/facets/EscrowBondFacet.sol` (line 91) and in
`evm/Proxy.sol`, and every `reentrancy` hit that touches USDC. This list is a starting point, not a
list of findings.

Useful filters:

```bash
slither . --print human-summary --filter-paths "lib|tests|script"        # size and risk summary
slither . --print function-summary --filter-paths "lib|tests|script"     # every function and its modifiers
slither . --detect arbitrary-send-erc20,controlled-delegatecall,unchecked-transfer --filter-paths "lib|tests|script"
```

(The three filter commands are **not verified here**; they are Slither's documented options.)

**Aderyn: not verified here.** The release page for Aderyn v0.6.8 lists an installer script but no Linux
tarball, `npm install @cyfrin/aderyn` returned 404, and there was no Rust toolchain on the machine. The
project's own install options are in its README (https://github.com/Cyfrin/aderyn): `cargo install aderyn`
or its installer. If you get it working, run it from the repository root:

```bash
aderyn contracts          # not verified here
```

**How to read a result.** For each hit, ask: can an outsider reach the line? what does it let them do?
Then write a test (5.3). No test, no finding.

**Learn more**

- Slither: https://github.com/crytic/slither and its wiki https://github.com/crytic/slither/wiki
- Aderyn: https://github.com/Cyfrin/aderyn
- Trail of Bits "Building Secure Contracts": https://secure-contracts.com/

### 5.3 Unit and integration testing, and writing a PoC

**Why here.** A report needs a Foundry test that fails or passes in a way that shows the bug. The repo
already has a deployed-diamond fixture; reuse it.

**Tools.** `forge test`, forge-std cheatcodes (`vm.prank`, `vm.warp`, `vm.expectRevert`, `deal`, `bound`).

**Install.** Foundry (section 2).

**Run the tests** (from `contracts/`):

```bash
forge test                                        # everything: 1006 passed, 1 skipped (verified)
forge test --match-path 'tests/adversarial/*'     # attacker-style tests
forge test --match-contract LedgerChallenge -vv   # one contract, with logs
forge test --match-test test_guardianOrOwnerHalts -vvvv   # one test, full traces
```

**Which fixture to start from.** `tests/adversarial/AdvBase.sol` builds a diamond shaped like mainnet
(chain id 1, so none of the test-chain relaxations apply): DeployProd's facets and cut, then owner, node
(settlement and volume oracle), guardian, Treasury, a mock USDC, bonds, demand tiers, charge limits and
the 6 h activation delay. Only outside roles act in the attacks. `tests/adversarial/AdvEconBase.sol` adds
the node's settlement steps (`_submit`, `_activateAt`, `_deposit`) and `tests/LedgerTree.sol` builds ledger
trees and proofs. Other fixtures: `tests/DiamondTestHelper.sol` (older, plain diamond),
`tests/FlywheelFixture.sol`, `tests/LedgerHeaders.sol`.

**Minimal PoC template** (this file is `contracts/tests/audit-examples/AuditPoC.t.sol`; copy it and
rename the contract):

```solidity
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../adversarial/AdvBase.sol";

contract AuditPoC is AdvBase {
    /// Access control: an outsider cannot pause.
    function test_outsiderCannotPause() public {
        vm.prank(attacker);
        vm.expectRevert("not the owner");
        SettlementFacet(diamond).setPaused(true);
        assertFalse(SettlementFacet(diamond).paused());
    }

    /// Money: a deposit leaves the diamond holding at least what it owes.
    function test_depositIsBacked() public {
        _fund(victim, 100 * USDC);
        vm.prank(victim);
        LedgerFacet(diamond).depositUSDC(100 * USDC);

        assertEq(usdc.balanceOf(diamond), 100 * USDC);
        assertGe(usdc.balanceOf(diamond), TreasuryFacet(diamond).obligations(address(usdc)));
    }

    /// Stateless fuzz: any deposit up to the uint64 account limit is booked 1:1.
    function testFuzz_depositBooked(uint64 amount) public {
        amount = uint64(bound(amount, 1, 1_000_000 * USDC));
        _fund(victim, amount);
        vm.prank(victim);
        LedgerFacet(diamond).depositUSDC(amount);
        (uint256 deposited,,,) = LedgerFacet(diamond).ledgerAccount(victim);
        assertEq(deposited, amount);
    }
}
```

```bash
cd contracts
forge test --match-path 'tests/audit-examples/AuditPoC.t.sol' -vvv
```

**Verified:** output of the example file (`forge test --match-path 'tests/audit-examples/*'`):

```
[PASS] testFuzz_depositBooked(uint64) (runs: 256, μ: 235639, ~: 235583)
[PASS] test_depositIsBacked() (gas: 263510)
[PASS] test_outsiderCannotPause() (gas: 50305)
Suite result: ok. 3 passed; 0 failed; 0 skipped
```

**How to turn a suspicion into a PoC**

1. State the claim in one line: "an account with no deposit can withdraw X".
2. Build the starting state with the fixture (`_fund`, `_deposit`, `_submit`, `_activateAt`; look at
   `tests/adversarial/AdvSettlement.t.sol` and `AdvClaims.t.sol` for full flows with proofs).
3. Act as the attacker only: `vm.prank(attacker)` or `vm.startPrank(attacker)`. Do not use `owner`,
   `node` or `guardian` for the attacking call (those are privileged keys, and findings that need
   them are out of scope).
4. Assert the harm: a balance that should not move, or an `expectRevert` that does not fire.
5. Make the test fail for the right reason when the bug is present, and name it after the bug.
6. Run it twice, and once with a different fuzz seed (`forge test --fuzz-seed 1`).

**Coverage** (to see what the tests do not touch; **not verified here**; it recompiles without the
optimizer and may need `--ir-minimum`):

```bash
forge coverage --report summary --ir-minimum
```

**Learn more**

- Foundry book, tests: https://book.getfoundry.sh/forge/tests
- Cheatcodes: https://book.getfoundry.sh/cheatcodes/
- Writing tests: https://book.getfoundry.sh/forge/writing-tests

### 5.4 Fuzzing and stateful invariant testing

**Why here.** The escrow, the roots and the claims are state machines. The worst bugs sit in unusual
orders (request, activate, then cancel, then veto, then claim). Invariant testing explores orders for you.

**Tools.** Foundry fuzz and invariant tests (built in); Medusa and Echidna (optional).

**Install.** Foundry (section 2). Medusa and Echidna are prebuilt binaries:

```bash
# Medusa (Go binary) and Echidna (Haskell binary), Linux x86_64
curl -sL -o medusa.tgz https://github.com/crytic/medusa/releases/download/v1.5.1/medusa-linux-x64.tar.gz
tar xzf medusa.tgz && install -m755 medusa ~/.local/bin/medusa
curl -sL -o echidna.tgz https://github.com/crytic/echidna/releases/download/v2.4.0/echidna-2.4.0-x86_64-linux.tar.gz
tar xzf echidna.tgz && install -m755 echidna ~/.local/bin/echidna
# Both call crytic-compile (installed with Slither above) and need solc 0.8.30 first on PATH
ln -sf ~/.local/share/svm/0.8.30/solc-0.8.30 ~/.local/bin/solc    # Foundry downloads this on first build
export PATH=~/.local/bin:~/.local/share/audit-venv/bin:$PATH
```

**Verified:** `medusa --version` prints `medusa version 1.5.1`; `echidna --version` prints `Echidna 2.4.0`.

**Stateless fuzz.** Any test with arguments is fuzzed. `testFuzz_depositBooked` above runs 256 inputs by
default (`foundry.toml`: `fuzz = { runs = 256 }`). More: `forge test --fuzz-runs 5000`.

**Stateful invariants in Foundry.** A handler contract exposes the actions users can take; the engine
calls them in random order and checks the `invariant_*` functions after each call.
The repo's own example is `tests/adversarial/AdvInvariant.t.sol` (users, agents, node, outsiders, over
escrow, jobs, x402, roots and claims). Run it:

```bash
cd contracts
forge test --match-path 'tests/adversarial/AdvInvariant.t.sol'
```

**Verified** output (three invariants, 128 runs, 10,240 calls, 0 reverts):

```
[PASS] invariant_classBounds
[PASS] invariant_noWithdrawalAboveEntitlement
[PASS] invariant_solvent
 AdvInvariantTest invariants (runs: 128, calls: 10240, reverts: 0)
```

**A small invariant you can copy** (`contracts/tests/audit-examples/AuditInvariant.t.sol`):

```solidity
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "../adversarial/AdvBase.sol";

contract MiniHandler is Test {
    address internal immutable diamond;
    SimpleERC20 internal immutable usdc;
    address[3] internal actors = [address(0x1000), address(0x2000), address(0x3000)];
    uint256 public deposited; // ghost: everything the handler put in

    constructor(address d, address token) {
        (diamond, usdc) = (d, SimpleERC20(token));
    }

    function deposit(uint256 who, uint256 amount) external {
        address u = actors[who % 3];
        amount = bound(amount, 1, 1_000 * 1e6);
        usdc.mint(u, amount);
        vm.startPrank(u);
        usdc.approve(diamond, amount);
        LedgerFacet(diamond).depositUSDC(amount);
        vm.stopPrank();
        deposited += amount;
    }

    function requestWithdraw(uint256 who, uint256 amount) external {
        vm.prank(actors[who % 3]);
        LedgerFacet(diamond).requestWithdraw(bound(amount, 1, 2_000 * 1e6));
    }

    function cancelWithdraw(uint256 who) external {
        vm.prank(actors[who % 3]);
        try LedgerFacet(diamond).cancelWithdraw() {} catch {}
    }
}

contract AuditInvariant is AdvBase {
    MiniHandler internal h;

    function setUp() public override {
        super.setUp();
        h = new MiniHandler(diamond, address(usdc));
        targetContract(address(h));
    }

    /// The diamond holds at least what it owes.
    function invariant_solvent() public view {
        assertGe(usdc.balanceOf(diamond), TreasuryFacet(diamond).obligations(address(usdc)));
    }

    /// Nothing but deposits moved USDC in, and no withdrawal has executed.
    function invariant_balanceEqualsDeposits() public view {
        assertEq(usdc.balanceOf(diamond), h.deposited());
    }
}
```

```bash
forge test --match-path 'tests/audit-examples/AuditInvariant.t.sol'
# keep runs short while you iterate; raise them for a final check:
FOUNDRY_INVARIANT_RUNS=64 FOUNDRY_INVARIANT_DEPTH=50 forge test --match-contract AuditInvariant
```

**Verified:**

```
[PASS] invariant_balanceEqualsDeposits
[PASS] invariant_solvent
 AuditInvariant invariants (runs: 256, calls: 128000, reverts: 0)
```
(The `FOUNDRY_INVARIANT_RUNS` line is not separately verified here; it is Foundry's documented
environment override.)

Tips: add actions that cross roles (a handler that submits roots as the node, then activates, vetoes,
withdraws and claims, as `AdvInvariant.t.sol` does); keep the handler honest unless you are testing a
specific attacker; write the ghost variables first, then the invariant.

**Medusa and Echidna.** Both fuzz a self-contained contract and need no Foundry cheatcodes. A small target
is `contracts/tests/audit-examples/FuzzProps.sol` (two properties on `LibBounds` and an assertion on
`LibLedgerProof.depth`). Run from `contracts/`:

```bash
export PATH=~/.local/bin:~/.local/share/audit-venv/bin:$PATH
medusa fuzz --config tests/audit-examples/medusa.json
echidna tests/audit-examples/FuzzProps.sol --contract FuzzProps --config tests/audit-examples/echidna.yaml
echidna tests/audit-examples/FuzzProps.sol --contract FuzzProps --test-mode assertion --test-limit 20000
```

**Verified.** Medusa: `Test summary: 4 test(s) passed, 0 test(s) failed` (30 s, about 440,000 calls).
Echidna, property mode: `property_boundsRoundTrip: passing`, `property_minMinerBpsAtMost10000: passing`
(20,000 calls). Echidna, assertion mode: `checkDepth(uint256): passing`, `AssertionFailed(..): passing`.
Medusa writes a `crytic-export/` folder in the directory you run it from; delete it afterwards.
Medusa resolves `target` in `medusa.json` relative to the config file, and it needs coverage on
(`"coverageEnabled": true`); with coverage off it crashed in our run.

To fuzz the whole diamond with Medusa or Echidna you need to deploy the facets yourself in the target's
constructor; the Foundry route (`AdvBase`) is much shorter. That route is **not verified here** with
Medusa or Echidna.

**Learn more**

- Fuzz testing: https://book.getfoundry.sh/forge/fuzz-testing
- Invariant testing: https://book.getfoundry.sh/forge/invariant-testing
- Medusa: https://github.com/crytic/medusa
- Echidna: https://github.com/crytic/echidna
- Trail of Bits fuzzing guides: https://secure-contracts.com/

### 5.5 Formal verification and symbolic execution

**Why here.** Fuzzing finds bugs; proofs rule them out for all inputs. It is practical on small pure
functions. Here: the Merkle-sum proof library (`LibLedgerProof.sol`), which decides who gets paid.
Whole-diamond proofs are a large job; do not expect them in a hackathon.

**Tools.** Halmos (symbolic execution of Foundry tests). Certora Prover and the Solidity SMTChecker are
optional and **not verified here**.

**Install.**

```bash
~/.local/share/audit-venv/bin/pip install halmos
ln -sf ~/.local/share/audit-venv/bin/halmos ~/.local/bin/halmos
halmos --version
```

**Verified:** `halmos --version` prints `halmos 0.3.3`. (A plain `pip install` of its Z3 dependency is a
57 MB download; allow time on a slow link.)

**Symbolic tests** (`contracts/tests/audit-examples/AuditHalmos.t.sol`). Functions named `check_*` are
symbolic for halmos; `forge test` ignores them.

```solidity
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import "forge-std/Test.sol";
import "../../evm/libraries/LibLedgerProof.sol";

contract AuditHalmos is Test {
    /// depth(count) is the least d >= 1 with 2^d >= count.
    function check_depth(uint256 count) public pure {
        vm.assume(count >= 1 && count <= 1024);
        uint256 d = LibLedgerProof.depth(count);
        assert((uint256(1) << d) >= count);
        assert(d == 1 || (uint256(1) << (d - 1)) < count);
    }

    /// Different (account, charged, credited) never give the same leaf hash.
    function check_leafHashInjective(address a, uint64 c, uint64 r, address a2, uint64 c2, uint64 r2) public pure {
        if (LibLedgerProof.leafHash(a, c, r) == LibLedgerProof.leafHash(a2, c2, r2)) {
            assert(a == a2 && c == c2 && r == r2);
        }
    }
}
```

```bash
cd contracts
halmos --contract AuditHalmos --loop 12
```

**Not verified here.** Halmos installed and prints its version, but the run did not finish: halmos's own
`forge build` (it adds extra output, so it cannot reuse the normal build cache) was still compiling after
45 minutes and we stopped it. The two checks in `AuditHalmos.t.sol` compile and are ignored by
`forge test`, but they were **not run under halmos**. To try it, run it once as a long job (build first with
`forge build --ast --extra-output storageLayout metadata` so halmos finds a warm cache; this is also
unverified) and consider checking only `--function check_depth`.

Halmos runs `forge build` for you with extra output, so expect a long first run on this repository.
`--loop 12` lets the `depth` loop unroll far enough for the bounds in the test. If a check says
`[TIMEOUT]` or `[ERROR]`, narrow the `vm.assume` ranges. A counterexample (`[FAIL]`) prints concrete
inputs; turn them into a normal Foundry test.

**Ideas to try next:** `LibLedgerProof.climb` and `resolve` (can a proof of absence be forged?),
`LibBounds.set`, `LibParams.check`, the selector bookkeeping in `LibDiamond.removeFunction`.

**Optional, not verified here**

- Solidity SMTChecker: add `[profile.smt]` with `model_checker` settings to a copy of `foundry.toml`
  and build with `FOUNDRY_PROFILE=smt forge build`. It is slow on via-IR code; try it on one library.
  https://docs.soliditylang.org/en/latest/smtchecker.html
- Certora Prover: needs an account and a `.conf` and spec file written by you.
  https://docs.certora.com/

**Learn more**

- Halmos: https://github.com/a16z/halmos
- Foundry book, symbolic-friendly tests: https://book.getfoundry.sh/forge/tests
- Certora docs: https://docs.certora.com/
- SMTChecker: https://docs.soliditylang.org/en/latest/smtchecker.html

### 5.6 Differential and mutation testing

**Differential testing.** *Why here:* the node (Go) and the contracts must compute the same hashes and
the same Merkle-sum proofs byte for byte. A mismatch is a real bug (money paid or refused wrongly). The
repo ships the Go side's vectors and tests that read them.

| Vector file | Read by | Checks |
|---|---|---|
| `pkg/ledger/testvectors/ledger_vectors.json` | `tests/LedgerVectors.t.sol`, `LedgerProof.t.sol`, `LedgerHeaders.t.sol` | ledger leaf, node and header hashes, trees, proofs |
| `pkg/flywheel/testvectors/entitlement.json` | `tests/FlywheelVectors.t.sol` | `Protocol_State_Root`, entitlement leaves |
| `pkg/consensus/selection/testvectors/block_hash.json` | `tests/EpochBlockHash.t.sol` | the epoch block hash chain |
| `pkg/crypto/bls/testvectors/*.json` | `tests/BLSMessageHash.t.sol`, `BLSAggregate.t.sol` | BLS message preimage, `submitEpoch` |

`foundry.toml` allows read access only to these four directories (`fs_permissions`), so a test can read
a vector file with `vm.readFile("../pkg/ledger/testvectors/ledger_vectors.json")` and nothing else.

```bash
cd contracts
forge test --match-path 'tests/LedgerVectors.t.sol'
forge test --match-path 'tests/{LedgerProof,FlywheelVectors,EpochBlockHash,BLSMessageHash}.t.sol'
```

**Verified:** `Ran 6 test suites in 1.31s: 23 tests passed, 0 failed, 0 skipped` (these six files:
`LedgerVectors`, `LedgerProof`, `FlywheelVectors`, `EpochBlockHash`, `BLSMessageHash`, `StorageLayout`).

To go further without the Go code: write your own independent implementation of the leaf, node and header
hashes (Python with `eth-hash`, or JavaScript with `ethers`) from `LibLedgerProof.sol` and
`LibLedger.headerHash`, generate random trees, and compare them with the contract through
`forge test` or `cast call`. Any difference is a lead.

**Mutation testing.** *Why here:* it asks "if I break this line, does any test notice?". A mutant that
survives is a place where the tests are weak, so a bug could hide there. Use it to choose where to look.

Gambit (Certora) is a single prebuilt binary:

```bash
curl -sL -o ~/.local/bin/gambit https://github.com/Certora/gambit/releases/download/v1.0.6/gambit-linux-v1.0.6
chmod +x ~/.local/bin/gambit
```

**Verified:** the binary runs, and this command generates mutants of one library:

```bash
cd contracts
gambit mutate --filename evm/libraries/LibBounds.sol --num_mutants 5 --outdir /tmp/gambit_out
```

It printed `Generated 5 mutants in 0.21 seconds`. Gambit needs `solc` on your PATH (see the Medusa
install above). The next step, copying each mutant over the original and re-running the matching test
file (for `LibBounds`: `forge test --match-path tests/ParamBounds.t.sol`), was **not verified here**
because each re-run recompiles via-IR code. A mutant that passes all tests is a gap in the tests.

Vertigo-rs (https://github.com/RareSkills/vertigo-rs) runs mutants against the Foundry tests end to end.
It needs a Rust toolchain: **not verified here**.

Mutation runs are slow on this repository (each mutant recompiles via-IR code). Mutate one library at a
time and test it with its own test file only.

**Learn more**

- Gambit docs: https://docs.certora.com/en/latest/docs/gambit/index.html
- Vertigo-rs: https://github.com/RareSkills/vertigo-rs
- Foundry book, `vm.readFile` and `fs_permissions`: https://book.getfoundry.sh/cheatcodes/fs

### 5.7 Local fork testing

**Why here.** The live Sepolia diamond holds real upgrade history and real state (about 200 settled
epochs, registered miners, intents). A fork lets you attack that state without touching the network.

**Tools.** `anvil`, `cast`, `forge test --fork-url`.

**Install.** Foundry (section 2).

**Read the live diamond (read-only calls to a public RPC):**

```bash
export RPC=https://ethereum-sepolia-rpc.publicnode.com        # the RPC named in deployments/sepolia.json
export DIAMOND=0x72a70e949362670Bf8bceAd24eFC5b8f950aa08b
cast chain-id --rpc-url $RPC                                   # 11155111
cast call $DIAMOND 'owner()(address)' --rpc-url $RPC
cast call $DIAMOND 'settlementOracle()(address)' --rpc-url $RPC
cast call $DIAMOND 'ledgerGuardian()(address)' --rpc-url $RPC
cast call $DIAMOND 'paused()(bool)' --rpc-url $RPC
cast call $DIAMOND 'usdcToken()(address)' --rpc-url $RPC
cast call $DIAMOND 'stateSequence()(uint256)' --rpc-url $RPC
cast call $DIAMOND 'facetAddresses()(address[])' --rpc-url $RPC
```

**Verified** (read on 17 Dec 2026): `owner()` = `0xC0A3FB6d3F1f4B54617d29ffbdA4663Af5F96e2e`,
`settlementOracle()` = `0x71cA4dF7a1931609C9060058B899fFdF79F384d0`, `ledgerGuardian()` =
`0x18578B2283a2538f3850b0746c36895b2c6635c6`, `paused()` = `false`, `usdcToken()` =
`0xcc194e1a843B658526D0D5C431f670028582Ae17`, `stateSequence()` = 208 (it grows every epoch),
`facetAddresses()` = 20 addresses. All match `deployments/sepolia.json`.

**Fork and attack locally:**

```bash
anvil --fork-url $RPC --port 8545 &          # a private copy; nothing you do leaves your machine
cast call $DIAMOND 'owner()(address)' --rpc-url http://127.0.0.1:8545

# act as any address on the fork (impersonation exists only on anvil)
cast rpc anvil_impersonateAccount 0x00000000000000000000000000000000000BAD0 --rpc-url http://127.0.0.1:8545
cast rpc anvil_setBalance 0x00000000000000000000000000000000000BAD0 0xDE0B6B3A7640000 --rpc-url http://127.0.0.1:8545
cast send $DIAMOND 'setPaused(bool)' true --from 0x00000000000000000000000000000000000BAD0 \
  --unlocked --rpc-url http://127.0.0.1:8545     # must revert: not the owner
```

**Verified** on a fork of Sepolia block 12355691: the `setPaused` call from the made-up address reverts with
`Failed to estimate gas: ... execution reverted: not the owner`. With the owner impersonated on the fork,
the same call succeeds (`status 1 (success)`), `paused()` on the fork then reads `true`, and `paused()` on
the real chain still reads `false`. Impersonating the owner shows only that the fork is writable; it is not
a finding.

Never put `--rpc-url $RPC` on a `cast send`. Use `http://127.0.0.1:8545` for every write.

**Fork tests in Foundry.** Run any test against the fork state with `--fork-url`. The example
`contracts/tests/audit-examples/AuditFork.t.sol` skips itself unless the chain is Sepolia:

```solidity
contract AuditFork is Test {
    ILive internal constant LIVE = ILive(0x72a70e949362670Bf8bceAd24eFC5b8f950aa08b);

    function setUp() public {
        vm.skip(block.chainid != 11155111);
    }

    function test_liveMatchesDeploymentRecord() public view {
        assertEq(LIVE.owner(), 0xC0A3FB6d3F1f4B54617d29ffbdA4663Af5F96e2e);
        assertEq(LIVE.usdcToken(), 0xcc194e1a843B658526D0D5C431f670028582Ae17);
        assertEq(LIVE.facetAddresses().length, 20);
    }

    function test_liveHoldsAtLeastItsObligations() public view {
        address usdc = LIVE.usdcToken();
        assertGe(IBal(usdc).balanceOf(address(LIVE)), LIVE.obligations(usdc));
    }

    function test_forkOutsiderCannotPause() public {
        vm.prank(address(0xBAD));
        vm.expectRevert("not the owner");
        LIVE.setPaused(true);
        assertFalse(LIVE.paused());
    }
}
```

```bash
cd contracts
forge test --match-path 'tests/audit-examples/AuditFork.t.sol' --fork-url $RPC -vv
```

**Verified:**

```
[PASS] test_forkOutsiderCannotPause() (gas: 45833)
[PASS] test_liveHoldsAtLeastItsObligations() (gas: 43686)
[PASS] test_liveMatchesDeploymentRecord() (gas: 80275)
Suite result: ok. 3 passed; 0 failed; 0 skipped
```

Without `--fork-url` the file reports `[SKIP: skipped] setUp()`, so a plain `forge test` still passes.

Use `--fork-block-number <n>` to pin a block so results repeat. Forge caches RPC responses; a rate-limited
public RPC may slow you down: use your own provider key if you have one (keep it out of the repository).
The Sepolia USDC is a mock that anyone can mint, so on the fork `deal` or `mint` freely.

The existing test `tests/UpgradeDiamondLivePlan.t.sol` uses a stored snapshot of the live routes
(`tests/fixtures/sepolia-diamond-facets.txt`, block 12242780), not a live fork.

**Check the deployment against the source.** `scripts/mainnet/verify-deployment.sh deployments/sepolia.json`
compares chain values and facet bytecode with a local build. Clone with `git clone --recursive`: a clone
without the nested submodules builds facets whose metadata hash differs from Sepolia, and the facet
comparison then fails. **Verified** (17 Dec 2026, fresh `git clone --recursive`, `forge build`, then the script): every facet and linked library reports `ok` and the script ends with `deployment verified`. A mismatch from a non-recursive build is not a
finding.

**Learn more**

- Anvil: https://book.getfoundry.sh/anvil/
- Fork testing: https://book.getfoundry.sh/forge/fork-testing
- `cast`: https://book.getfoundry.sh/cast/

### 5.8 AI-assisted auditing

**Why here.** Language models are good at reading a lot of code quickly, listing hypotheses, and writing
test scaffolding. They are also confident when wrong. They invent functions, misread modifiers, and
describe "bugs" that the code already prevents. This challenge pays for reproducible findings only.

**Rules that keep it useful**

1. **A claim is not a finding until a Foundry test shows it.** If the assistant says "anyone can drain
   X", you write the test (5.3) and it either shows the drain or it does not. Never submit a report you
   have not reproduced yourself.
2. **Give the assistant the real code.** Paste the function and the libraries it calls, not a summary.
   Ask it to cite file and line, then check each citation.
3. **Ask for attack hypotheses, not verdicts.** Good prompts: "list every way a caller who is not the owner
   could change `ledger.activeSeq`", "what state must exist for `executeWithdraw` to pay more than the
   request?", "which invariant in section 4 does this function put at risk?".
4. **Make it argue against itself.** Ask for the exact guard that blocks its attack. Read that guard.
5. **Check the scope.** Many AI "findings" need the owner key, the node key, a mock-USDC quirk, or a known
   limit in `docs/ops/contracts.md`. Those are out of scope (section 1).
6. **Let it write boilerplate.** Handlers, fixtures and proof builders are fine to generate. Review them:
   a wrong handler makes a green invariant meaningless. Break the code on purpose to see the test go red.
7. **No unverified reports.** Do not paste model output into an advisory. Write the report yourself from
   what you reproduced (section 6). Duplicate or unreproducible reports waste the maintainers' time.
8. **Keep private code private.** The repository is public, but your draft findings are not. Check what
   your tool sends and stores before you paste an unreported vulnerability into a hosted assistant.

**A workflow that works**

```
read docs + section 4  ->  pick one property (P-number)  ->  ask for 5 attack ideas
        ->  for each idea: find the guarding code  ->  write a PoC test  ->  it passes? discard, note why
                                                                      ->  it fails the property? minimise, report
```

**Learn more**

- OpenAI, Anthropic and Google publish usage guidance for their own assistants; read your tool's.
- Foundry book (for the PoC step): https://book.getfoundry.sh/

---

## 6. Submitting a finding

Submit **only** through GitHub private vulnerability reporting:

**https://github.com/telegraphprotocol/telegraph-contracts/security/advisories/new**

Do not use email. Do not open a public Issue. Do not post the details anywhere else (Discord, X, gists)
before the maintainers reply. Only you and the maintainers can see your report; GitHub records the time
of submission, which is used for first-to-report.

One vulnerability per report. A good report has:

1. **Title.** One line: what breaks, in which contract.
2. **Affected code.** Contract, function and line, at the commit in section 1 (for example
   `contracts/evm/facets/LedgerFacet.sol:97`). Name the deployed facet address if the issue is in the
   live deployment.
3. **Impact.** What an attacker gains or what breaks, and who loses what, in USDC or in protocol state.
   Say which role the attacker needs (none, a user, a registered miner). Findings that need the owner or
   another privileged key are out of scope.
4. **Root cause.** The wrong assumption, in two or three sentences.
5. **PoC.** A Foundry test against this repository that runs with one command, for example
   `forge test --match-test test_exploit_name -vvv`. Put the full test in the report. Say which fixture it
   uses and what the output shows. If it needs a fork, say the block number.
6. **Severity reasoning.** Impact and likelihood, in your own words: how much can be lost, what the
   attacker must hold or do, and how often it can be repeated. The maintainers decide the final rating.
7. **Suggested fix** (optional): a small diff is welcome.
8. **For the hackathon challenge:** your **Anjoman handle** and a **payout address** (an address you
   control on the network named in the challenge terms).

Before you send: re-run the PoC on a clean checkout, check the advisory does not duplicate something in
`docs/ops/contracts.md`, and remove anything that is not yours to share. The maintainers reply in the
report thread while they verify and fix.

---

## 7. How winners are determined

These are the Season II Part 2 rules on [anjoman.ai](https://anjoman.ai/dashboard/hackathon/season-2/part-2/rules) (section 10 and the judging section). If anything here differs, the rules page wins.

- **Prize:** one $150 award for the strongest independently verified finding in the authorised scope.
- **Judging:** judges pick the strongest verified in-scope finding by severity, realistic impact, reproducibility and exploitability under authorised conditions.
- **Duplicates:** reports of the same root cause count once. Between otherwise equal duplicates, the first complete valid private report wins. GitHub records each report's submission time.
- **Deadline:** 1 January 2027, 23:59 UTC (Part 2 opened 17 December 2026, 00:00 UTC).
- **After the deadline:** independent review and provisional results. You have 72 hours after your result notice to appeal a factual, eligibility or scoring error.
- **Rules of engagement:** test only the authorised versions, deployments and environments. Do not move live funds, disrupt services, access private data or test without authorisation. Coordinate disclosure with Telegraph: do not publish a finding before it is resolved.
- **Payment:** prizes are competitive, and qualifying does not guarantee a payment. Eligibility, identity checks, tax and payout follow the official prize-payment terms on anjoman.ai.

Every method in this guide is optional. One clear, reproducible report is worth more than many unverified ones.

---

## 8. Files added for this guide

All under `contracts/tests/audit-examples/`. They add tests and config only; no contract or existing test
was changed.

| File | What | Result |
|---|---|---|
| `AuditPoC.t.sol` | PoC template: access control, money, stateless fuzz | 3 passed |
| `AuditInvariant.t.sol` | small stateful invariant with a handler | 2 invariants passed, 256 runs |
| `AuditFork.t.sol` | reads and a local attack on the live diamond, fork only | 3 passed with `--fork-url`, skipped without |
| `AuditHalmos.t.sol` | `check_*` symbolic tests for halmos | compiles; halmos run not verified |
| `FuzzProps.sol` | target for Medusa and Echidna | Medusa 4 passed; Echidna passing |
| `medusa.json`, `echidna.yaml` | their configs | see 5.4 |
