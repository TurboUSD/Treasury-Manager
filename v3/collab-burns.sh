#!/usr/bin/env bash
# Burns the booked token halves of the TurboX collab (DGUY, DCAT, IPOD) through CollabRouter, on Base.
#
#   bash collab-burns.sh            the TEST collab (0xdF10…), with your test wallet (its owner)
#   COLLAB=0x… bash collab-burns.sh  any collab; the key must be its owner (first time) or operator
#
# First run: deploys CollabRouter (linked to the RouteLib the treasury v3 already put on Base), allows it on
# the collab, then burns. The router address is kept in .collab-router.env for the next runs.
# Needs: foundry (forge, cast). Cost: ~0.00002 ETH for the router, ~0.00001 ETH per burn.
set -euo pipefail
cd "$(dirname "$0")"

RPC=${BASE_RPC_URL:-https://mainnet.base.org}
COLLAB=${COLLAB:-0xdF102a587d9D2cbD8b8ae995410439eB8882a4b7}
ROUTELIB=0xc5425DF9e0C98FcB0e8da265Db69cE6453a68C22
WETH=0x4200000000000000000000000000000000000006
UR=0x6fF5693b99212Da76ad316178A184AB56D299b43
PERMIT2=0x000000000022D473030F116dDEE9F6B43aC78BA3
DEAD=0x000000000000000000000000000000000000dEaD
RENV=.collab-router.env
LOG="collab-burns-$(date +%Y%m%d-%H%M%S).log"
exec > >(tee -a "$LOG") 2>&1

pass() { echo "   ✅ $*"; }
fail() { echo "   ❌ $*"; }
retry() { # retries reads/sends that the public RPC drops now and then
  local i out
  for i in 1 2 3 4 5; do
    if out=$("$@" 2>&1); then echo "$out"; return 0; fi
    if echo "$out" | grep -qiE "block not found|dns error|error sending request|connect|timed out|429|rate limit"; then sleep 3; else echo "$out" >&2; return 1; fi
  done
  echo "$out" >&2; return 1
}
num() { awk '{print $1}'; }

echo "Collab burns on Base · collab $COLLAB · log $LOG"
[ -n "${PK:-}" ] || { read -r -s -p "Private key of the collab's owner/operator (test wallet for the test collab): " PK; echo; }
[[ "$PK" == 0x* ]] || PK="0x$PK"
ME=$(cast wallet address --private-key "$PK")
echo "Wallet $ME · $(retry cast balance "$ME" -e -r "$RPC") ETH"
[ "$(retry cast code $ROUTELIB -r "$RPC")" != "0x" ] || { fail "RouteLib not found on Base at $ROUTELIB"; exit 1; }

ROUTER=${ROUTER:-}
[ -z "$ROUTER" ] && [ -f "$RENV" ] && ROUTER=$(grep -E '^ROUTER=' "$RENV" | cut -d= -f2)
if [ -z "$ROUTER" ]; then
  echo; echo "▶ Deploying CollabRouter"
  out=$(retry forge create src/CollabRouter.sol:CollabRouter --rpc-url "$RPC" --private-key "$PK" --broadcast \
    --libraries src/libraries/RouteLib.sol:RouteLib:$ROUTELIB --constructor-args $WETH $UR $PERMIT2)
  ROUTER=$(echo "$out" | awk '/Deployed to:/ {print $3}')
  [ -n "$ROUTER" ] || { echo "$out"; fail "deploy"; exit 1; }
  echo "ROUTER=$ROUTER" > "$RENV"
  pass "CollabRouter: $ROUTER"
  sleep 2
fi

if [ "$(retry cast call "$COLLAB" "swapTargets(address)(bool)" "$ROUTER" -r "$RPC")" != "true" ]; then
  echo; echo "▶ Allowing the router on the collab"
  retry cast send "$COLLAB" "setSwapTarget(address,bool)" "$ROUTER" true --private-key "$PK" -r "$RPC" >/dev/null
  sleep 2
  [ "$(retry cast call "$COLLAB" "swapTargets(address)(bool)" "$ROUTER" -r "$RPC")" = "true" ] && pass "allowed" || { fail "setSwapTarget"; exit 1; }
fi

echo; echo "▶ Burns"
lines=$(COLLAB=$COLLAB ROUTER=$ROUTER retry forge script script/CollabBurns.s.sol --rpc-url "$RPC" | grep -E "^ +(BURN|SKIP)" || true)
[ -n "$lines" ] || { fail "nothing to read from the collab"; exit 1; }
echo "$lines" | grep SKIP | sed 's/^ */   · /' || true
ok=0; bad=0
while read -r _ pid name usdc data; do
  [ -n "${data:-}" ] || continue
  token=$(retry cast call "$COLLAB" "partners(uint256)(address,bool,string)" "$pid" -r "$RPC" | head -1)
  before=$(retry cast call "$token" "balanceOf(address)(uint256)" $DEAD -r "$RPC" | num)
  if h=$(retry cast send "$COLLAB" "$data" --private-key "$PK" -r "$RPC" --gas-limit 2500000 --json); then
    tx=$(echo "$h" | sed -n 's/.*"transactionHash":"\(0x[0-9a-f]*\)".*/\1/p'); st=$(echo "$h" | sed -n 's/.*"status":"\(0x[01]\)".*/\1/p')
    echo "      tx $tx  status $st"
    sleep 3
    after=$(retry cast call "$token" "balanceOf(address)(uint256)" $DEAD -r "$RPC" | num)
    left=$(retry cast call "$COLLAB" "books(uint256)(uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256)" "$pid" -r "$RPC" | head -1 | num)
    if [ "$st" = "0x1" ] && [ "$left" = "0" ]; then
      pass "$name (project $pid): $usdc USDC units bought and burned $(cast from-wei $(echo "$after - $before" | bc)) tokens · https://basescan.org/tx/$tx"; ok=$((ok + 1))
    else fail "$name (project $pid): status $st, still booked $left"; bad=$((bad + 1)); fi
  else fail "$name (project $pid): not sent"; bad=$((bad + 1)); fi
done <<< "$(echo "$lines" | grep BURN | sed 's/^ *//')"

echo; echo "Done: $ok burned, $bad failed. Router $ROUTER · log $LOG"
