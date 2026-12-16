#!/bin/bash
# Keep-alive watchdog (runs every 5 min via cron on Linux or LaunchAgent on macOS).
# - Checks worker count and log freshness (kills + restarts stalled workers)
# - Ensures caffeinate is running on macOS
# - Never wipes progress checkpoints (shard_*_w*.txt)
set -uo pipefail
cd "$(dirname "$0")"

export HOME="${HOME:-$HOME}"
export PYTHONUNBUFFERED=1

IS_MAC=0
if [[ "$(uname -s)" == "Darwin" ]]; then
  IS_MAC=1
fi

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
STALE_SEC="${STALE_LOG_SEC:-900}"

if [[ "$IS_MAC" -eq 1 ]]; then
  HUNT_MODE="${HUNT_MODE:-random}"
  RAND_WORKERS="${RAND_WORKERS:-8}"
  SEQ_WORKERS="${SEQ_WORKERS:-16}"
else
  HUNT_MODE="${HUNT_MODE:-sequential}"
  RAND_WORKERS="${RAND_WORKERS:-8}"
  SEQ_WORKERS="${SEQ_WORKERS:-16}"
fi

if [[ "$HUNT_MODE" == "sequential" ]]; then
  WORKERS=1
  EXPECT="${EXPECT_SHARD_PROCS:-$SEQ_WORKERS}"
  SHARDS=()
  for i in $(seq 0 $((SEQ_WORKERS - 1))); do
    SHARDS+=("seq_${i}")
  done
elif [[ "$HUNT_MODE" == "hybrid" ]]; then
  WORKERS=1
  EXPECT="${EXPECT_SHARD_PROCS:-16}"
  SHARDS=(univ_0 univ_1 univ_2 univ_3 univ_4 univ_5 univ_6 univ_7 rand_0 rand_1 rand_2 rand_3 rand_4 rand_5 rand_6 rand_7)
elif [[ "$HUNT_MODE" == "random" ]]; then
  WORKERS=1
  EXPECT="${EXPECT_SHARD_PROCS:-$RAND_WORKERS}"
  SHARDS=()
  for i in $(seq 0 $((RAND_WORKERS - 1))); do
    SHARDS+=("rand_${i}")
  done
else
  WORKERS="${WORKERS_PER_SHARD:-4}"
  EXPECT="${EXPECT_SHARD_PROCS:-$((WORKERS * 4))}"
  SHARDS=(low_fwd low_rev high_fwd high_rev)
fi

if [[ "$IS_MAC" -eq 1 ]]; then
  if ! pgrep -x caffeinate >/dev/null 2>&1; then
    nohup caffeinate -dims >/dev/null 2>&1 &
  fi
fi

count_procs() {
  ps -eo args= 2>/dev/null | awk '/python/ && /seed_shard\.py --shard / && /--unique-words/ {c++} END {print c+0}'
}

worker_pids() {
  local shard="$1" nw="$2" wid="$3"
  ps -eo pid=,args= 2>/dev/null | awk -v s="$shard" -v n="$nw" -v w="$wid" '
    /python/ && index($0, "seed_shard.py --shard " s " --workers " n " --worker-id " w " ") && index($0, "--unique-words") {print $1}
  '
}

log_age_sec() {
  local f="$1" mtime=""
  [[ -f "$f" ]] || { echo ""; return 0; }
  if [[ "$IS_MAC" -eq 1 ]]; then
    mtime=$(stat -f %m "$f" 2>/dev/null || echo "")
  else
    mtime=$(stat -c %Y "$f" 2>/dev/null || echo "")
  fi
  [[ -n "$mtime" ]] || { echo ""; return 0; }
  echo $(( $(date +%s) - mtime ))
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

if [[ "$IS_MAC" -eq 0 && -f tg_notify.py ]]; then
  "${PYTHON:-python3}" tg_notify.py --sync >> tg_notify.log 2>&1 || true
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

chmod +x start_linux_primary.sh start_mac_primary.sh kill_shards.sh status_shards.sh load_api_keys.sh 2>/dev/null || true

if [[ "$IS_MAC" -eq 1 ]]; then
  if ! HUNT_MODE="$HUNT_MODE" RAND_WORKERS="$RAND_WORKERS" WORKERS_PER_SHARD="$WORKERS" FORCE_RESTART=0 ./start_mac_primary.sh >> "$LOG" 2>&1; then
    echo "$TS start_mac_primary FAILED" >> "$LOG"
    exit 1
  fi
else
  if ! HUNT_MODE="$HUNT_MODE" RAND_WORKERS="$RAND_WORKERS" WORKERS_PER_SHARD="$WORKERS" FORCE_RESTART=0 ./start_linux_primary.sh >> "$LOG" 2>&1; then
    echo "$TS start_linux_primary FAILED" >> "$LOG"
    exit 1
  fi
fi

sleep 2
N2="$(count_procs)"
echo "$TS after procs=$N2" >> "$LOG"

if [[ "$N2" -lt "$EXPECT" ]]; then
  echo "$TS WARN still below expect ($N2 < $EXPECT)" >> "$LOG"
  exit 1
fi
exit 0
