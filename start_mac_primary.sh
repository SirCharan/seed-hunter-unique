#!/bin/bash
# Mac primary hunter — UNIQUE-WORDS parallel random checkers (MacBook Air M2).
# Keeps Mac awake via caffeinate, then runs 8 parallel random unique-word workers
# (1 per M2 core, or set RAND_WORKERS=6 for cooler fanless operation).
#
# Usage:
#   ./start_mac_primary.sh
#   RAND_WORKERS=6 FORCE_RESTART=1 ./start_mac_primary.sh
set -euo pipefail
cd "$(dirname "$0")"

export HUNT_MODE="${HUNT_MODE:-random}"
export RAND_WORKERS="${RAND_WORKERS:-8}"
export UNIQUE_WORDS="${UNIQUE_WORDS:-1}"
export BACKEND="${BACKEND:-rpc}"
export CHECK_MODE="${CHECK_MODE:-both}"
export CHAINS="${CHAINS:-ethereum}"
export BATCH_SIZE="${BATCH_SIZE:-250}"
export MAX_CONCURRENT="${MAX_CONCURRENT:-12}"
export RPC_RPS="${RPC_RPS:-25}"
export SAVE_ACTIVITY="${SAVE_ACTIVITY:-1}"
export ENRICH_ETHERSCAN="${ENRICH_ETHERSCAN:-1}"

if ! pgrep -x caffeinate >/dev/null 2>&1; then
  nohup caffeinate -dims sleep infinity >/dev/null 2>&1 &
  echo "caffeinate started pid $!"
else
  echo "caffeinate already running: $(pgrep -x caffeinate | tr '\n' ' ')"
fi

echo "=== Mac primary (seed-hunter-unique / ${HUNT_MODE}) ==="
echo "RAND_WORKERS=$RAND_WORKERS  BATCH_SIZE=$BATCH_SIZE  UNIQUE_WORDS=$UNIQUE_WORDS"
exec ./start_linux_primary.sh
