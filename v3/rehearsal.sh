#!/usr/bin/env bash
# A full rehearsal on Base from a throwaway wallet, before the real thing. Nothing points at TurboUSD: no
# contract verified, no real merchant or treasury, ownership never handed over.
#
#   ./rehearsal.sh
#
#   1. a test TreasuryManager v3 (same code, unverified), owned and operated by the test wallet
#   2. its smoke test: 0.0001 ETH of each of the 6 tokens bought and half sold back
#   3. the TurboX sale test (store/packages/foundry/collab-test.sh): the test sales contract with the
#      neutral "Sample Collectible" NFT, 3 orders at 0.10 USDC (USDC bought with ETH), burns, the strategic
#      2.5% sent to the test treasury as WETH and the treasury buying DGUY with it, the draw, leftovers back
#
# It asks for the test wallet's private key (memory only); the Pinata JWT comes from store/packages/nft/.env.
# Everything is written to rehearsal-<date>.log here (no keys). Fund the wallet from an exchange, not from
# one of our wallets, so nothing links it to us. It needs about 0.003 ETH: ~0.001 of gas, 0.0007 left in the test treasury as tokens,
# 0.0002 for the test order paid in ETH; the rest stays in the wallet.
set -uo pipefail
cd "$(dirname "$0")"

RPC=${RPC:-https://mainnet.base.org}
STORE=$(cd ../../store/packages/foundry 2>/dev/null && pwd) || { echo "store/packages/foundry not found next to turbousd-treasury"; exit 1; }
LOG="$(pwd)/rehearsal-$(date +%Y%m%d-%H%M%S).log"
NEED=2500000000000000 # 0.0025 ETH at the start

echo "Rehearsal on Base from a throwaway wallet. The key is asked once and kept in memory only."
read -r -s -p "Private key of the test wallet: " PK; echo
[[ "$PK" == 0x* ]] || PK="0x$PK"
export PK
exec > >(tee -a "$LOG") 2>&1
echo "Run $(date -u +%FT%TZ)   log $LOG"
ME=$(cast wallet address --private-key "$PK") || { echo "That is not a private key."; exit 1; }
echo "Test wallet $ME"

while :; do
  have=$(cast balance "$ME" -r "$RPC")
  [ "$(echo "$have >= $NEED" | bc)" = 1 ] && { echo "ETH $(cast from-wei $have) ✅"; break; }
  echo "It has $(cast from-wei $have) ETH; it needs 0.0025 (0.003 recommended)."
  read -r -p "Send ETH to $ME, then press Enter (q to quit) " q </dev/tty
  [ "$q" = "q" ] && exit 1
done
grep -qs '^PINATA_JWT=..' ../../store/packages/nft/.env || { echo "No PINATA_JWT in store/packages/nft/.env"; exit 1; }

export ENVF=.rehearsal-treasury.env OPERATOR=$ME
unset ETHERSCAN_API_KEY
T_DEPLOY=no; T_SMOKE=no; C_TEST=no

echo; echo "════════ 1. Test treasury ════════"
if [ -f "$ENVF" ] && grep -q '^TREASURY_V3=0x' "$ENVF"; then
  echo "Already deployed in an earlier run: $(grep '^TREASURY_V3=' "$ENVF" | cut -d= -f2)"; T_DEPLOY=yes
else
  bash ./treasury-v3.sh deploy && T_DEPLOY=yes
fi
TREASURY=$(grep '^TREASURY_V3=' "$ENVF" 2>/dev/null | tail -1 | cut -d= -f2)

if [ "$T_DEPLOY" = yes ]; then
  echo; echo "════════ 2. Smoke test of the 6 routes ════════"
  if grep -qs '^SMOKE_DONE=1' "$ENVF"; then
    echo "Already done in an earlier run: not repeated."; T_SMOKE=yes
  else
    bash ./treasury-v3.sh smoke && { T_SMOKE=yes; echo "SMOKE_DONE=1" >> "$ENVF"; }
  fi
fi

echo; echo "════════ 3. TurboX sale test ════════"
if [ -n "$TREASURY" ]; then
  (cd "$STORE" && REHEARSAL=1 COLLAB_ENVF=.collab-rehearsal.env TEST_TREASURY=$TREASURY bash ./collab-test.sh all) && C_TEST=yes
else
  echo "Skipped: no test treasury."
fi

echo
echo "════════ Result ════════"
echo "Test treasury deployed      $([ $T_DEPLOY = yes ] && echo ✅ || echo ❌)   $TREASURY"
echo "Smoke test (6 routes)       $([ $T_SMOKE = yes ] && echo ✅ || echo ❌)"
echo "TurboX sale test            $([ $C_TEST = yes ] && echo ✅ || echo ❌)"
echo "Logs: $LOG"
echo "      and the sale test's own log in $STORE (collab-test-*.log)"
echo "Tell Claude: revisa el log"
