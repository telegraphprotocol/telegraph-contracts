#!/usr/bin/env bash
# verify-deployment.sh — MN-159/160: the deployment is the one on record and
# runs this checkout's code.
#
#   scripts/mainnet/verify-deployment.sh deployments/sepolia.json [RPC_URL]
#
# The record names every economic address (see deployments/README.md). Each is
# checked against the chain, and every facet the diamond's loupe lists must be
# byte-for-byte a contract compiled from this checkout (run `forge build` first;
# library link addresses are masked). Exits non-zero on any mismatch.
#
# Launch values: load the env file the deploy used (DeployProd's variables,
# docs/ops/contracts.md "Per-chain deploy values"); each value is checked against
# it, unset = DeployProd's live default. Live chains always; a test chain only
# with VERIFY_VALUES=1 (its DeployProd turns some values off: pass them).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
J=${1:?usage: $0 <deployment.json> [rpc]}
RPC=${2:-$(jq -r .rpc "$J")}
get() { jq -r ".$1" "$J" | tr 'A-F' 'a-f'; }
call() { cast call "$@" --rpc-url "$RPC" 2>/dev/null | awk 'NR==1{print $1}' | tr 'A-F' 'a-f'; }
fail=0
check() { if [ "$2" = "$3" ]; then echo "  ok   $1"; else echo "  FAIL $1: chain=$2 record=$3"; fail=1; fi; }

D=$(get diamond); U=$(get usdc)
check "chain id" "$(cast chain-id --rpc-url "$RPC")" "$(get chainId)"
# Dev and test chains (31337, 11155111, 84532) skip the live-chain checks below.
case "$(get chainId)" in 31337|11155111|84532) LIVE=0 ;; *) LIVE=1 ;; esac
case "$(get chainId)" in
    1)    check "USDC is Circle's on Ethereum" "$U" 0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48 ;;
    8453) check "USDC is Circle's on Base" "$U" 0x833589fcd6edb6e08f4c7c32d4f71b54bda02913 ;;
    143)  check "USDC is Circle's on Monad" "$U" 0x754704bc059f8c67012fed69bc8a327a5aafb603 ;;
    *)    [ "$LIVE" = 1 ] && check "USDC is Circle's (no address on record for chain $(get chainId): check by hand)" "$U" unknown ;;
esac
check "diamond usdcToken" "$(call "$D" 'usdcToken()(address)')" "$U"
# The ERC-173 owner gates every owner action, diamondCut included: it must be
# exactly the recorded owner, with no transfer pending.
OWNER=$(call "$D" 'owner()(address)')
check "diamond owner" "$OWNER" "$(get owner)"
check "no ownership transfer pending" "$(call "$D" 'pendingOwner()(address)')" 0x0000000000000000000000000000000000000000
check "Treasury" "$(call "$D" 'getTreasury()(address)')" "$(get treasury)"
check "settlement oracle (node key)" "$(call "$D" 'settlementOracle()(address)')" "$(get settlementOracle)"
# A live chain keeps the roles apart (audits A-08, AUD-04): neither the hot
# node key nor the Treasury is the owner, and the owner is a Safe needing at
# least 2 signatures.
if [ "$LIVE" = 1 ]; then
    for role in "settlement oracle:$(call "$D" 'settlementOracle()(address)')" "volume oracle:$(call "$D" 'volumeOracle()(address)')" \
                "Treasury:$(call "$D" 'getTreasury()(address)')"; do
        if [ "${role#*:}" = "$OWNER" ]; then check "${role%%:*} is not the owner" "${role#*:}" "not $OWNER"
        else check "${role%%:*} is not the owner" ok ok; fi
    done
    CODE=$(cast code "$OWNER" --rpc-url "$RPC" 2>/dev/null)
    if [ -n "$CODE" ] && [ "$CODE" != 0x ]; then check "owner is a contract (Safe or AccessManager)" ok ok
    else check "owner is a contract (Safe or AccessManager)" "${CODE:-unreadable}" "a contract"; fi
    if [ -n "$(call "$OWNER" 'ADMIN_ROLE()(uint64)')" ]; then
        # Route C (Base): the AccessManager owns the diamond; tier 1 holds its admin role behind a 48 h delay.
        echo "  ok   owner is an AccessManager"
        if [ "$(get tier1Root)" != null ]; then
            R=$(cast call "$OWNER" 'hasRole(uint64,address)(bool,uint32)' 0 "$(get tier1Root)" --rpc-url "$RPC" 2>/dev/null | awk '{print $1}' | xargs)
            [ "${R%% *}" = true ] && [ "${R##* }" -ge 172800 ] 2>/dev/null && echo "  ok   tier 1 root is the manager's admin, delay ${R##* } s" \
                || { echo "  FAIL tier 1 root admin role: '$R' (want true, delay >= 172800)"; fail=1; }
        fi
        [ "$(get deployer)" != null ] && check "deployer is not the manager's admin" \
            "$(call "$OWNER" 'hasRole(uint64,address)(bool,uint32)' 0 "$(get deployer)")" false
    else
        T=$(call "$OWNER" 'getThreshold()(uint256)')
        if [ "${T:-0}" -ge 2 ] 2>/dev/null; then echo "  ok   owner Safe threshold $T"
        else echo "  FAIL owner Safe threshold '${T:-unreadable}': must be at least 2"; fail=1; fi
    fi
fi
# Live chains need the veto window: with one validator it limits a stolen node key.
DELAY=$(cast call "$D" 'entitlementProposal(uint256)(uint64,uint64,bool,uint64)' 0 --rpc-url "$RPC" 2>/dev/null | sed -n 4p | awk '{print $1}')
if [ "$LIVE" = 1 ]; then
    if [ "${DELAY:-0}" -ge 21600 ] 2>/dev/null; then echo "  ok   activation delay $DELAY s"
    else echo "  FAIL activation delay '${DELAY:-unreadable}': must be at least 21600 s"; fail=1; fi
fi
check "revenue split: adapter share" "$(call "$D" 'adapterBps()(uint256)')" 3750
check "validator registration closed" "$(call "$D" 'validatorRegistrationOpen()(bool)')" false
# The migration import registers copies in other people's names; nothing is migrated on mainnet.
[ "$LIVE" = 1 ] && check "migration import closed" "$(call "$D" 'migrationOpen()(bool)')" false
[ "$(get registrationApprover)" != null ] && \
    check "registration approver" "$(call "$D" 'registrationApprover()(address)')" "$(get registrationApprover)"
# Launch values vs the deploy's env (unset = DeployProd's live default; Monad's refund cap is 200 gwei).
vals() { cast call "$D" "$@" --rpc-url "$RPC" 2>/dev/null | awk '{print $1}' | tr -d '[],' | xargs | tr ' ' ',' | tr 'A-F' 'a-f'; }
want() { local v; for n in "$@"; do v=${n#*=}; n=${n%%=*}; printf '%s,' "${!n:-$v}"; done | sed 's/,$//; s/ //g'; }
if [ "$LIVE" = 1 ] || [ "${VERIFY_VALUES:-0}" = 1 ]; then
    case "$(get chainId)" in 143) REFUND_WEI=200000000000 ;; *) REFUND_WEI=50000000000 ;; esac
    check "job base price" "$(vals 'jobBasePrice()(uint256)')" "$(want JOB_BASE_PRICE_USDC=1000000)"
    check "job callback gas" "$(vals 'protocolParams()(uint32,uint32,uint32,uint32,uint32,uint64,uint64,uint16,uint16,uint16)' | cut -d, -f4)" "$(want JOB_CALLBACK_GAS=500000)"
    check "protocol params" "$(vals 'protocolParams()(uint32,uint32,uint32,uint32,uint32,uint64,uint64,uint16,uint16,uint16)')" \
        "$(want WITHDRAW_BLOCKS=2 WITHDRAW_FALLBACK_SECONDS=604800 JOB_CANCEL_DELAY_SECONDS=3600 JOB_CALLBACK_GAS=500000 UNBOND_PERIOD_SECONDS=1814400 \
                MINER_MIN_PRICE_USDC=1000 VALIDATOR_MIN_STAKE_USD=0 VALIDATOR_BPS=2000 EVALUATOR_BPS=4000 ADAPTER_BPS=3750)"
    check "miner bond params" "$(vals 'minerBondParams()(uint64,uint64,uint64,uint32,uint32)')" \
        "$(want MINER_BOND_USDC=1000000 MINER_BOND_ADDITIONAL_USDC=100000 MINER_BOND_BULK_USDC=100000 MINER_BOND_FULL_PRICE_INTENTS=9 BOND_RELEASE_DELAY_SECONDS=172800)"
    check "entity bonds" "$(vals 'entityBonds()(uint64,uint64,uint256,uint256)' | cut -d, -f1-2)" "$(want ADAPTER_BOND_USDC=1000000 CONTRIBUTOR_BOND_USDC=1000000)"
    check "intent proposal params" "$(vals 'intentProposalParams()(uint64,bool)')" "$(want INTENT_PROPOSAL_BOND_USDC=1000000 INTENT_PROPOSAL_KEEP_ON_REJECT=false)"
    check "intent registration bond" "$(vals 'registerIntentUsd()(uint64)')" "$(want INTENT_REGISTER_BOND_USDC=1000000)"
    check "demand tiers" "$(vals 'getDemandTiers()(uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256)')" \
        "$(want DEMAND_TIER_THRESHOLDS=1000,10000,100000,1000000 DEMAND_TIER_MULTIPLIERS_BPS=10000,10000,10000,10000)"
    check "default charge limit" "$(vals 'chargeLimitOf(address)(uint256)' 0x0000000000000000000000000000000000000001)" "$(want AGENT_CHARGE_LIMIT_USDC=1000000000)"
    check "ledger charge cap" "$(vals 'ledgerTotals()(uint256,uint256,uint256,uint256,uint256)' | cut -d, -f5)" "$(want LEDGER_CHARGE_CAP_USDC=5000000000)"
    check "block spacing" "$(vals 'minBlockSpacing()(uint256)')" "$(want BLOCK_MIN_SPACING_SECONDS=21600)"
    check "activation delay value" "${DELAY:-unreadable}" "$(want ENTITLEMENT_ACTIVATION_DELAY=43200)"
    CAP=$(vals 'gasRefundMaxPrice()(uint256)')
    check "gas refund cap" "$CAP" "$(want GAS_REFUND_MAX_PRICE_WEI=$REFUND_WEI)"
    check "gas refund overhead" "$(vals 'gasRefundOverhead()(uint256)')" "$(want GAS_REFUND_OVERHEAD=36000)"
    # Refunds pay min(gas price, cap): a cap under the base fee leaves the node key short on every duty.
    BASE=$(cast base-fee --rpc-url "$RPC" 2>/dev/null)
    R=$(python3 -c 'import sys; c, b = int(sys.argv[1]), int(sys.argv[2]); print("fail" if c < b else "warn" if 2 * c < 3 * b else "ok")' "$CAP" "$BASE" 2>/dev/null)
    case "$R" in
        ok)   echo "  ok   gas refund cap vs base fee ($BASE wei)" ;;
        warn) echo "  warn gas refund cap $CAP under 1.5x the base fee $BASE" ;;
        *)    echo "  FAIL gas refund cap ${CAP:-unreadable} vs base fee ${BASE:-unreadable}: under it every refund is short"; fail=1 ;;
    esac
    check "param bounds (defaults stay)" "$(vals 'paramBounds()(uint256,uint256,uint256,uint256)')" 100000,1000000000000,100000000,2000
    BYPASS=false; [ "$LIVE" != 1 ] && [ "${GENESIS_BLS_BYPASS:-}" = true ] && BYPASS=true
    check "BLS bypass (epoch, job)" "$(vals 'blsBypass()(bool,bool)')" "$BYPASS,$BYPASS"
    check "volume oracle is the node key" "$(call "$D" 'volumeOracle()(address)')" "$(echo "${VOLUME_ORACLE:-$(get settlementOracle)}" | tr 'A-F' 'a-f')"
    [ "$(get ledgerGuardian)" != null ] && check "ledger guardian" "$(call "$D" 'ledgerGuardian()(address)')" "$(get ledgerGuardian)"
    check "admin import not routed" "$(call "$D" 'facetAddress(bytes4)(address)' 0x39d1882d)" 0x0000000000000000000000000000000000000000
fi
# Every catalog intent must be canonical, or no miner declaring it can register
# (audit 2026-10-31 #16). The e2e mock file is for tests only; kinds-*.json are upgrade files for the old testnet catalog (they name intents a fresh chain never had).
missing=0
for f in "$ROOT"/contracts/script/intents/*.json; do
    case "$(basename "$f")" in e2e_*|kinds-*) continue ;; esac
    for i in $(jq -r '.intents[].intent' "$f"); do
        [ "$(call "$D" 'isCanonicalIntent(string)(bool)' "$i")" = true ] ||
            { echo "  FAIL intent $i ($(basename "$f")) is not canonical: run RegisterIntentCatalog with this file"; missing=1; }
    done
done
[ "$missing" = 0 ] && echo "  ok   intent catalog registered (script/intents/*.json)" || fail=1

echo "  facets: on-chain code vs this checkout's build, and what each one routes"
FACETS=$(cast call "$D" 'facetAddresses()(address[])' --rpc-url "$RPC" | tr -d '[] ' | tr ',' ' ')
LIBS=$(mktemp)
for f in $FACETS; do
    echo "$f $(cast code "$f" --rpc-url "$RPC") $(cast call "$D" 'facetFunctionSelectors(address)(bytes4[])' "$f" --rpc-url "$RPC" | tr -d '[] ')"
done | python3 -c '
import json, glob, re, sys
def masked(code, refs):
    code = re.sub(r"__\$[0-9a-fA-F]{34}\$__", "0" * 40, code[2:] if code.startswith("0x") else code)
    code = bytearray(bytes.fromhex(code))
    for lib in refs.values():
        for offs in lib.values():
            for o in offs:
                code[o["start"]:o["start"] + o["length"]] = bytes(o["length"])
    return bytes(code)
built = {}
for p in glob.glob(sys.argv[1] + "/contracts/out/*.sol/*.json"):
    a = json.load(open(p)); d = a.get("deployedBytecode") or {}
    if len(d.get("object", "")) > 4:
        built.setdefault(len(d["object"]), []).append((p.split("/")[-1][:-5], d["object"], d.get("linkReferences") or {}))
abi = {}  # contract name -> its selectors
for p in glob.glob(sys.argv[1] + "/contracts/out/*.sol/*.json"):
    abi.setdefault(p.split("/")[-1][:-5], set()).update("0x" + v for v in (json.load(open(p)).get("methodIdentifiers") or {}).values())
# Never routed on a live chain (Talha 11-04 #5): the legacy bridge and token
# facets, and the F-04 gas functions.
legacy = {"CrossChainFacet", "GasFacet", "RewardFacet", "SignerFacet", "ERC20Facet"}
legacy_fns = {"WalletFacet": ("reimburseGas(", "setGasUsdcRate(")}  # audit F-04
legacy_sel = {"0x" + v for n, fns in legacy_fns.items()
              for k, v in (json.load(open(glob.glob(sys.argv[1] + "/contracts/out/*.sol/" + n + ".json")[0])).get("methodIdentifiers") or {}).items()
              if k.startswith(fns)}
live = sys.argv[3] == "1"
bad = 0
linked = {}  # library name -> the address every facet links it at
for line in sys.stdin:
    addr, code, sels = (line.split() + [""])[:3]
    hit = next(((n, refs) for n, obj, refs in built.get(len(code), []) if masked(code, refs) == masked(obj, refs)), None)
    print("  %s %s %s" % ("ok  " if hit else "FAIL", addr, hit[0] if hit else "matches no contract built from this checkout"))
    bad |= hit is None
    routed = {x.lower() for x in sels.split(",") if x}
    if hit:
        stale = routed - abi.get(hit[0], set())
        if stale:
            print("  FAIL %s routes selectors %s has no function for: %s" % (addr, hit[0], " ".join(sorted(stale))))
            bad = 1
        if live and (hit[0] in legacy or routed & legacy_sel):
            print("  FAIL %s (%s) routes a legacy or test-only function on a live chain" % (addr, hit[0]))
            bad = 1
    if hit:
        raw = bytes.fromhex(code[2:])
        for libs in hit[1].values():
            for lib, offs in libs.items():
                for o in offs:
                    at = "0x" + raw[o["start"]:o["start"] + 20].hex()
                    if linked.setdefault(lib, at) != at:
                        print("  FAIL %s is linked at %s and at %s" % (lib, linked[lib], at))
                        bad = 1
with open(sys.argv[2], "w") as f:
    for lib, at in sorted(linked.items()):
        f.write("%s %s\n" % (lib, at))
sys.exit(1 if bad else 0)
' "$ROOT" "$LIBS" "$LIVE" || fail=1

# The facets above were matched with their library addresses masked, so the
# libraries they call (the cut, BLS verification, registration, settlement
# config...) must be checked too, at exactly the addresses the facets embed.
echo "  linked libraries: on-chain code vs this checkout's build"
python3 -c '
import json, glob, re, subprocess, sys
root, rpc, seed = sys.argv[1], sys.argv[2], sys.argv[3]
def artifact(lib):
    found = glob.glob(root + "/contracts/out/*.sol/" + lib + ".json")
    d = (json.load(open(found[0])).get("deployedBytecode") or {}) if found else {}
    obj = re.sub(r"__\$[0-9a-fA-F]{34}\$__", "0" * 40, d.get("object", "")[2:])
    code = bytearray(bytes.fromhex(obj))
    imm = d.get("immutableReferences") or {}
    # A library with state-changing functions keeps its own address for call
    # protection: via-IR as the library_deploy_address immutable, the legacy
    # pipeline as PUSH20 at byte 1. A view-only library has none.
    spots = [(o["start"], o["length"]) for o in imm.get("library_deploy_address", [])]
    if not spots and code[:1] == b"\x73" and not any(code[1:21]):
        spots = [(1, 20)]
    return code, d.get("linkReferences") or {}, spots
linked = dict(line.split() for line in open(seed) if line.strip())
queue, seen, bad = sorted(linked), set(), 0
while queue:
    lib = queue.pop(0)
    if lib in seen:
        continue
    seen.add(lib)
    at = linked[lib]
    got = bytearray(bytes.fromhex(subprocess.check_output(["cast", "code", at, "--rpc-url", rpc], text=True).strip()[2:]))
    want, refs, spots = artifact(lib)
    self_addr = bytes.fromhex(at[2:])
    ok = len(got) == len(want) > 21 and all(got[s + n - 20:s + n] == self_addr and not any(got[s:s + n - 20]) for s, n in spots)
    if ok:
        # Mask its own address (checked above) and the libraries it links,
        # then compare; the linked ones are checked next.
        g, w = bytearray(got), bytearray(want)
        for s, n in spots:
            g[s:s + n] = w[s:s + n] = bytes(n)
        for libs in refs.values():
            for name, offs in libs.items():
                for o in offs:
                    nested = "0x" + bytes(got[o["start"]:o["start"] + 20]).hex()
                    if linked.setdefault(name, nested) != nested:
                        print("  FAIL %s is linked at %s and at %s" % (name, linked[name], nested))
                        bad = 1
                    queue.append(name)
                    g[o["start"]:o["start"] + 20] = w[o["start"]:o["start"] + 20] = bytes(20)
        ok = g == w
    print("  %s %s %s" % ("ok  " if ok else "FAIL", at, lib if ok else lib + ": code does not match this checkout"))
    bad |= not ok
sys.exit(1 if bad else 0)
' "$ROOT" "$RPC" "$LIBS" || fail=1
rm -f "$LIBS"

[ "$fail" = 0 ] && echo "deployment verified" || echo "deployment does NOT match the record"
exit "$fail"
