#!/usr/bin/env bash
# TreasuryManager v3 on Base: deploy, smoke test, hand over, check.
#
#   ./treasury-v3.sh all        the whole thing, guided step by step (start here): checks the wallet and its ETH,
#                               deploys and verifies, smoke test, handover, and the Trezor's accept (here or on
#                               Basescan). It can be run again: it resumes where it stopped.
#   ./treasury-v3.sh deploy     from AMI's hot wallet: deploys v3 (+ its two libraries), registers DGUY, DCAT,
#                               BLUECHIP, BASECAT, TEMU and IPOD with their routes, sets AMI's operator (the same as v2)
#   ./treasury-v3.sh smoke      from AMI's hot wallet, still the owner: wraps 0.0007 ETH into the treasury, buys
#                               0.0001 ETH of each token, sells half of each back (75% ₸USD kept, 25% USDC to the
#                               owner), checks every step. The only real test of the tokenized-stock routes:
#                               Base's B20 tokens cannot be run in a fork.
#   ./treasury-v3.sh handover   from AMI's hot wallet: proposes turbousd.base.eth as the new owner
#   ./treasury-v3.sh accept     with turbousd.base.eth's Trezor plugged in: accepts ownership (two-step, as in v2)
#   ./treasury-v3.sh status     owner, operator, routes, balances and prices
#
# Keys are asked for when needed and kept in memory only. The deployed address is kept in .treasury-v3.env.
# Needs Foundry (forge, cast). Optional: ETHERSCAN_API_KEY to verify the contracts on Basescan.
set -euo pipefail
cd "$(dirname "$0")"

RPC=${RPC:-https://mainnet.base.org}
ENVF=${ENVF:-.treasury-v3.env} # rehearsal.sh keeps its own
WETH=0x4200000000000000000000000000000000000006
USDC=0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913
TUSD=0x3d5e487B21E0569048c4D1A60E98C36e1B09DB07
NEW_OWNER=0x29c3246636977351B7F7238F77A873E62320799D # turbousd.base.eth (owner of the v2 treasury)
TOKENS=(0xe34356DCD3d7bb991248F322E4ec31B5d60Bc54e 0x2e39d91ebbf9d032Fe119AEF84Be115F13DB5B0C 0xB200000000000000000000cFbdF64a8706a94a01 0xB2000000000000000000004c27f6523082f41D01 0xa4CCdeaeB02e574aaF89EB39bCa73169327dcCcc 0xA6af0cEa8FBC93E1eCcC00f1FdD9a0BBa251FeE1)
NAMES=(DGUY DCAT BLUECHIP BASECAT TEMU IPOD)
SMOKE_EACH=${SMOKE_EACH:-100000000000000} # 0.0001 ETH of each token: enough to prove a route

[ -f "$ENVF" ] && source "$ENVF"

ok=0; bad=0
pass() { echo "   ✅ $*"; ok=$((ok + 1)); }
fail() { echo "   ❌ $*"; bad=$((bad + 1)); }
step() { echo; echo "▶ $*"; }
num() { awk '{print $1}'; }
gt() { [ "$(echo "$1 > $2" | bc)" = 1 ]; } # big numbers: token amounts overflow bash integers
sub() { echo "$1 - $2" | bc; }
bal() { cast call "$1" 'balanceOf(address)(uint256)' "$2" -r "$RPC" | num; }
ask_key() { # PROMPT → PK (asked once per run: the guided run reuses it)
  if [ -n "${PK:-}" ] && [ -n "${ME:-}" ]; then return; fi
  [ -n "${PK:-}" ] || { read -r -s -p "$1: " PK; echo; } # rehearsal.sh hands the key over in PK
  [[ "$PK" == 0x* ]] || PK="0x$PK"
  ME=$(cast wallet address --private-key "$PK")
  echo "   wallet $ME   ETH $(cast balance "$ME" -e -r "$RPC")"
}
need_t() { [ -n "${TREASURY_V3:-}" ] || { echo "No v3 deployed yet: ./treasury-v3.sh deploy"; exit 1; }; }
tx() { cast send --rpc-url "$RPC" --private-key "$PK" "$@" >/dev/null && sleep 2; } # sleep: let the next read see it

deploy() {
  [ -z "${TREASURY_V3:-}" ] || { echo "Already deployed: $TREASURY_V3 (delete $ENVF to deploy again)"; exit 1; }
  [ -d lib/forge-std ] && [ -d lib/openzeppelin-contracts ] || { echo "Libraries missing in lib/ (forge-std, openzeppelin-contracts)."; exit 1; }
  ask_key "Private key of AMI's hot wallet (deploys and owns v3 until the handover)"
  local verify=()
  [ -n "${ETHERSCAN_API_KEY:-}" ] && verify=(--verify --etherscan-api-key "$ETHERSCAN_API_KEY" --chain 8453)
  step "Deploying"
  local log
  # Base's public RPC is several nodes behind one address: the newest block may not have reached the node that
  # answers next ("block not found"). The simulation starts a few blocks back, and is retried if it still happens.
  local try ok_deploy=""
  for try in 1 2 3 4; do
    log=$(PRIVATE_KEY=$PK BASE_RPC_URL=$RPC forge script script/DeployTreasuryV3.s.sol --rpc-url "$RPC" --fork-block-number $(( $(cast block-number -r "$RPC") - 5 )) --broadcast --slow ${verify[@]+"${verify[@]}"} 2>&1) && { ok_deploy=1; break; }
    echo "$log" | grep -qiE "block not found|dns error|error sending request|connect|timed out|429|rate limit" || break
    echo "   the RPC did not answer well (a lagging node or a network blip); trying again ($try/4)"; sleep 6
  done
  [ -n "$ok_deploy" ] || { echo "$log" | tail -30; exit 1; }
  TREASURY_V3=$(echo "$log" | awk -F= '/TREASURY_V3=/ {print $2}' | tr -d ' ' | head -1)
  echo "TREASURY_V3=$TREASURY_V3" >> "$ENVF"
  pass "TreasuryManager v3 at $TREASURY_V3"
  check_setup "$ME"
  echo; echo "Next: ./treasury-v3.sh smoke"
}

check_setup() { # EXPECTED_OWNER
  [ "$(cast call $TREASURY_V3 'owner()(address)' -r $RPC)" = "$1" ] && pass "owner $1" || fail "owner"
  echo "   operator $(cast call $TREASURY_V3 'authorizedOperator()(address)' -r $RPC)"
  for i in 0 1 2 3 4 5; do
    if [ "$(cast call $TREASURY_V3 'isRouted(address)(bool)' ${TOKENS[$i]} -r $RPC)" = "true" ]; then
      p=$(cast call $TREASURY_V3 'routedPriceUsd(address)(uint256,uint256)' ${TOKENS[$i]} -r $RPC | num | tr '\n' ' ')
      set -- $p
      pass "${NAMES[$i]} routed: price \$$(cast from-wei $1) · mcap \$$(cast from-wei $2 | cut -d. -f1)"
    else fail "${NAMES[$i]} not routed"; fi
  done
}

smoke() {
  need_t
  ask_key "Private key of AMI's hot wallet (the v3 owner)"
  [ "$(cast call $TREASURY_V3 'owner()(address)' -r $RPC)" = "$ME" ] || { echo "This wallet is not the v3 owner."; exit 1; }

  step "1. $(cast from-wei $(( SMOKE_EACH * 7 ))) ETH into the treasury as WETH"
  local need=$(( SMOKE_EACH * 7 )) have
  have=$(bal $WETH $TREASURY_V3)
  if [ "$have" -lt "$need" ]; then
    tx $WETH "deposit()" --value $(( need - have ))
    tx $WETH "transfer(address,uint256)" $TREASURY_V3 $(( need - have ))
  fi
  ! gt "$need" "$(bal $WETH $TREASURY_V3)" && pass "treasury holds $(cast from-wei $(bal $WETH $TREASURY_V3)) WETH" || fail "WETH in"

  step "2. Buying $(cast from-wei $SMOKE_EACH) ETH of each token"
  for i in 0 1 2 3 4 5; do
    local t=${TOKENS[$i]} b0 b1 q
    q=$(cast call $TREASURY_V3 'quoteRoute(address,uint256,bool)(uint256)' $t $SMOKE_EACH true -r $RPC | num)
    b0=$(bal $t $TREASURY_V3)
    if tx $TREASURY_V3 "buyStrategicToken(address,uint256)" $t $SMOKE_EACH --gas-limit 1500000; then
      # the public RPC's nodes can be a block apart: read again for a few seconds before calling it a miss
      local r; for r in 1 2 3 4 5; do b1=$(bal $t $TREASURY_V3); gt "$b1" "$b0" && break; sleep 2; done
      if gt "$b1" "$b0"; then pass "${NAMES[$i]}: got $(cast from-wei $(sub $b1 $b0)) (quote $(cast from-wei $q), $(echo "($b1 - $b0) * 100 / $q" | bc)% of it)"
      else fail "${NAMES[$i]}: nothing received"; fi
    else fail "${NAMES[$i]}: buy reverted"; fi
  done

  step "3. Selling half of each back (75% → ₸USD in the treasury, 25% → USDC to you)"
  for i in 0 1 2 3 4 5; do
    local t=${TOKENS[$i]} b tu0 tu1 u0 u1
    b=$(bal $t $TREASURY_V3); gt "$b" 1 || { fail "${NAMES[$i]}: nothing to sell"; continue; }
    tu0=$(bal $TUSD $TREASURY_V3); u0=$(bal $USDC $ME)
    if tx $TREASURY_V3 "rebalanceStrategicToken(address,uint256)" $t $(echo "$b / 2" | bc) --gas-limit 1500000; then
      tu1=$(bal $TUSD $TREASURY_V3); u1=$(bal $USDC $ME)
      gt "$tu1" "$tu0" && gt "$u1" "$u0" && pass "${NAMES[$i]}: +$(cast from-wei $(sub $tu1 $tu0)) ₸USD kept, +$(cast from-wei $(sub $u1 $u0) 6) USDC to you" || fail "${NAMES[$i]}: sell split"
    else fail "${NAMES[$i]}: sell reverted"; fi
  done

  step "4. Nothing stuck halfway"
  for s in 0xb200000000000000000000d9192b6B456483C2E8:AMZNc 0xb20000000000000000000078ee7ce2fE4908108C:NVDAc 0xb200000000000000000000Fd2f87532B90095211:MUc 0xb200000000000000000000C2e324d24d7eEcd1fb:AAPLc $USDC:USDC; do
    [ "$(bal ${s%%:*} $TREASURY_V3)" = "0" ] && pass "no ${s##*:} left in the treasury" || fail "${s##*:} left in the treasury"
  done
  [ "$(cast balance $TREASURY_V3 -r $RPC)" = "0" ] && pass "no loose ETH" || fail "loose ETH"

  echo; echo "Smoke test: $ok passed, $bad failed."
  [ "$bad" = "0" ] && echo "Next: ./treasury-v3.sh handover"
  [ "$bad" = "0" ]
}

handover() {
  need_t
  ask_key "Private key of AMI's hot wallet (the v3 owner)"
  tx $TREASURY_V3 "transferOwnership(address)" $NEW_OWNER
  [ "$(cast call $TREASURY_V3 'pendingOwner()(address)' -r $RPC)" = "$NEW_OWNER" ] && pass "turbousd.base.eth proposed as owner" || fail "handover"
  echo "Next, from turbousd.base.eth's wallet: ./treasury-v3.sh accept"
}

accept() {
  need_t
  # turbousd.base.eth lives on a Trezor: cast signs on the device, no key leaves it.
  # Another account on the Trezor: TREZOR_HD_PATH="m/44'/60'/0'/0/N" ./treasury-v3.sh accept
  local hd=(); [ -n "${TREZOR_HD_PATH:-}" ] && hd=(--mnemonic-derivation-path "$TREZOR_HD_PATH")
  ME=$(cast wallet address --trezor ${hd[@]+"${hd[@]}"})
  [ "$ME" = "$NEW_OWNER" ] || { echo "The Trezor account is $ME, not turbousd.base.eth. Set TREZOR_HD_PATH."; exit 1; }
  echo "Confirm acceptOwnership() on the Trezor..."
  cast send --rpc-url "$RPC" --trezor ${hd[@]+"${hd[@]}"} $TREASURY_V3 "acceptOwnership()" >/dev/null
  [ "$(cast call $TREASURY_V3 'owner()(address)' -r $RPC)" = "$NEW_OWNER" ] && pass "turbousd.base.eth owns v3" || fail "accept"
}

status() {
  need_t
  echo "TreasuryManager v3: $TREASURY_V3"
  echo "owner $(cast call $TREASURY_V3 'owner()(address)' -r $RPC)   pending $(cast call $TREASURY_V3 'pendingOwner()(address)' -r $RPC)"
  echo "WETH $(cast from-wei $(bal $WETH $TREASURY_V3))   ₸USD $(cast from-wei $(bal $TUSD $TREASURY_V3))"
  check_setup "$(cast call $TREASURY_V3 'owner()(address)' -r $RPC)"
  for i in 0 1 2 3 4 5; do echo "   ${NAMES[$i]} held: $(cast from-wei $(bal ${TOKENS[$i]} $TREASURY_V3))"; done
}

# ─────────────────────────── the guided run ───────────────────────────
pause() { read -r -p "   $1 [Enter] " _; }
yes_no() { local a; read -r -p "   $1 [Y/n] " a; [[ ! "$a" =~ ^[nN] ]]; }

all() {
  echo "TreasuryManager v3, step by step. Keys are asked once and kept in memory only."

  step "1/5 · AMI's hot wallet (it deploys, runs the smoke test as owner, then hands over)"
  ask_key "Private key of AMI's hot wallet"
  local need=1500000000000000 have
  while :; do
    have=$(cast balance "$ME" -r "$RPC")
    if [ -n "${TREASURY_V3:-}" ] || ! gt "$need" "$have"; then pass "ETH $(cast from-wei $have)"; break; fi
    echo "   It has $(cast from-wei $have) ETH; it needs about 0.0015 (gas ~0.0005, smoke 0.0007 into the treasury)."
    local q; read -r -p "   Send ETH to $ME, then press Enter (q to quit) " q
    [ "$q" = "q" ] && exit 1
  done
  if [ -z "${TREASURY_V3:-}" ] && [ -z "${ETHERSCAN_API_KEY:-}" ]; then
    read -r -s -p "   Etherscan API key, to verify the contract on Basescan (Enter to skip): " ETHERSCAN_API_KEY; echo
    export ETHERSCAN_API_KEY
  fi

  step "2/5 · Deploy"
  if [ -n "${TREASURY_V3:-}" ]; then
    pass "already deployed: $TREASURY_V3"
  else
    echo "   This wallet is also AMI's operator: make sure AMI is not sending an operation right now."
    pause "Ready to deploy?"
    deploy
  fi

  step "3/5 · Smoke test"
  local owner; owner=$(cast call $TREASURY_V3 'owner()(address)' -r $RPC)
  if [ "$owner" != "$ME" ]; then
    echo "   Skipped: this wallet is no longer the owner."
  else
    echo "   0.0007 ETH into the treasury; 0.0001 ETH of each token bought and half sold back. The only real"
    echo "   test of the tokenized-stock routes (they cannot be simulated), done while this wallet is still owner."
    if yes_no "Run it?"; then smoke || { echo "   The smoke test failed: stopping before the handover. Send me the output."; exit 1; }; fi
  fi

  step "4/5 · Handover to turbousd.base.eth"
  owner=$(cast call $TREASURY_V3 'owner()(address)' -r $RPC)
  if [ "$owner" = "$NEW_OWNER" ]; then
    pass "turbousd.base.eth already owns it"
  elif [ "$(cast call $TREASURY_V3 'pendingOwner()(address)' -r $RPC)" = "$NEW_OWNER" ]; then
    pass "turbousd.base.eth already proposed"
  else
    pause "Propose turbousd.base.eth as the new owner?"
    handover
  fi

  step "5/5 · turbousd.base.eth accepts (Trezor)"
  if [ "$(cast call $TREASURY_V3 'owner()(address)' -r $RPC)" != "$NEW_OWNER" ]; then
    echo "   1) Trezor plugged into this Mac: sign here"
    echo "   2) Basescan: https://basescan.org/address/$TREASURY_V3#writeContract"
    echo "      Connect Wallet (the Trezor through MetaMask or Rabby) → acceptOwnership → Write"
    local how; read -r -p "   1 or 2? " how
    if [ "$how" = "1" ]; then
      accept
    else
      while [ "$(cast call $TREASURY_V3 'owner()(address)' -r $RPC)" != "$NEW_OWNER" ]; do pause "Sign acceptOwnership on Basescan, then press"; done
      pass "turbousd.base.eth owns v3"
    fi
  else
    pass "turbousd.base.eth owns v3"
  fi

  echo
  status
  echo
  echo "Done. TreasuryManager v3: $TREASURY_V3"
  echo "Next: the real collab is deployed with COLLAB_TREASURY=$TREASURY_V3, and AMI is pointed to this address."
}

case "${1:-}" in
all) all ;;
deploy) deploy ;;
smoke) smoke ;;
handover) handover ;;
accept) accept ;;
status) status ;;
*) sed -n 2,20p "$0" ;;
esac
