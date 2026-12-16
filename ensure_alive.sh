#!/bin/bash
# Cron every 5 min: restart unique-words hunt if workers died or stalled.
# Linux default (HUNT_MODE=hybrid): 8 universe-slice workers + 8 random workers = 16 procs
# Mac default: 4 shards × 2 workers = 8 procs (start_mac_primary.sh + caffeinate)
set -uo pipefail
cd "$(dirname "$0")"

export HOME="${HOME:-/home/ubuntu}"
export PYTHONUNBUFFERED=1

if [[ "$(uname -s)" == "Darwin" ]]; then
  EXPECT="${EXPECT_SHARD_PROCS:-8}"
  n=$(pgrep -f 'seed_shard.py --shard' 2>/dev/null | wc -l | tr -d ' ')
  if [[ "$n" -lt "$EXPECT" ]]; then
    echo "$(date -Iseconds) ensure_alive: have=$n expect=$EXPECT — restarting"
    if ! pgrep -x caffeinate >/dev/null 2>&1; then
      nohup caffeinate -dims sleep infinity >/dev/null 2>&1 &
    fi
    FORCE_RESTART=0 ./start_mac_primary.sh
  else
    echo "$(date -Iseconds) ensure_alive: ok procs=$n"
  fi
  exit 0
fi

# --- Linux ---
# shellcheck source=/dev/null
source ./load_api_keys.sh 2>/dev/null || true

if [[ -f .venv/bin/activate ]]; then
  # shellcheck source=/dev/null
  source .venv/bin/activate
fi

export PYTHON="${PYTHON:-}"
if [[ -z "$PYTHON" && -x .venv/bin/python ]]; then
  export PYTHON="$(pwd)/.venv/bin/python"
fi

LOG="${ENSURE_ALIVE_LOG:-ensure_alive.log}"
TS="$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
HUNT_MODE="${HUNT_MODE:-hybrid}"
STALE_SEC="${STALE_LOG_SEC:-900}"

if [[ "$HUNT_MODE" == "hybrid" ]]; then
  WORKERS=1
  EXPECT="${EXPECT_SHARD_PROCS:-16}"
  SHARDS=(univ_0 univ_1 univ_2 univ_3 univ_4 univ_5 univ_6 univ_7 rand_0 rand_1 rand_2 rand_3 rand_4 rand_5 rand_6 rand_7)
else
  WORKERS="${WORKERS_PER_SHARD:-4}"
  EXPECT="${EXPECT_SHARD_PROCS:-$((WORKERS * 4))}"
  SHARDS=(low_fwd low_rev high_fwd high_rev)
fi

count_procs() {
  ps -C python,python3 -o args= 2>/dev/null | grep -F -- 'seed_shard.py --shard ' | grep -cF -- '--unique-words' || true
}

worker_pids() {
  local shard="$1" nw="$2" wid="$3"
  ps -C python,python3 -o pid=,args= 2>/dev/null | awk -v s="$shard" -v n="$nw" -v w="$wid" '
    index($0, "seed_shard.py --shard " s " --workers " n " --worker-id " w " ") && index($0, "--unique-words") {print $1}
  '
}

log_age_sec() {
  local f="$1"
  if [[ ! -f "$f" ]]; then
    echo ""
    return 0
  fi
  echo $(( $(date +%s) - $(stat -c %Y "$f") ))
}

kill_stalled=()
for shard in "${SHARDS[@]}"; do
  for wid in $(seq 0 $((WORKERS - 1))); do
    pids="$(worker_pids "$shard" "$WORKERS" "$wid")"
    [[ -z "$pids" ]] && continue
    age="$(log_age_sec "shard_${shard}_w${wid}.log")"
    [[ -z "$age" ]] && continue
    if (( age > STALE_SEC )); then
      echo "$TS STALL ${shard} w${wid} log_age=${age}s — killing hung worker" >> "$LOG"
      # shellcheck disable=SC2086
      kill $pids 2>/dev/null || true
      kill_stalled+=("${shard}:w${wid}")
    fi
  done
done

if ((${#kill_stalled[@]} > 0)); then
  sleep 1
fi

N="$(count_procs)"
if [[ "$N" -ge "$EXPECT" && ${#kill_stalled[@]} -eq 0 ]]; then
  echo "$TS ok procs=$N (want>=$EXPECT mode=$HUNT_MODE)" >> "$LOG"
  exit 0
fi

if ((${#kill_stalled[@]} > 0)); then
  echo "$TS RESTART procs=$N want>=$EXPECT stalled=${kill_stalled[*]} — starting missing workers" >> "$LOG"
else
  echo "$TS RESTART procs=$N want>=$EXPECT mode=$HUNT_MODE — starting missing workers" >> "$LOG"
fi

chmod +x start_linux_primary.sh kill_shards.sh status_shards.sh load_api_keys.sh 2>/dev/null || true

if ! HUNT_MODE="$HUNT_MODE" WORKERS_PER_SHARD="$WORKERS" FORCE_RESTART=0 ./start_linux_primary.sh >> "$LOG" 2>&1; then
  echo "$TS start_linux_primary FAILED" >> "$LOG"
  exit 1
fi

sleep 2
N2="$(count_procs)"
echo "$TS after procs=$N2" >> "$LOG"

if [[ "$N2" -lt "$EXPECT" ]]; then
  echo "$TS WARN still below expect ($N2 < $EXPECT)" >> "$LOG"
  exit 1
fi
exit 0
