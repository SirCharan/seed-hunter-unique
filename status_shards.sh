#!/bin/bash
set -uo pipefail
cd "$(dirname "$0")"

if [[ "$(uname -s)" == "Darwin" ]]; then
  HUNT_MODE="${HUNT_MODE:-random}"
  WPS=1
  EXPECT="${RAND_WORKERS:-8}"
else
  HUNT_MODE="${HUNT_MODE:-sequential}"
  if [[ "$HUNT_MODE" == "sequential" ]]; then
    WPS=1
    EXPECT="${SEQ_WORKERS:-16}"
  elif [[ "$HUNT_MODE" == "hybrid" ]]; then
    WPS=1
    EXPECT=16
  else
    WPS="${WORKERS_PER_SHARD:-4}"
    EXPECT=$((WPS * 4))
  fi
fi

echo "TIME: $(date '+%Y-%m-%d %H:%M %Z')"
echo "DISK: $(df -h . | awk 'NR==2 {print $4}') free"
echo "SHARD_PROCS: $(ps -eo args= 2>/dev/null | awk '/python/ && /seed_shard\.py --shard / && /--unique-words/ {c++} END {print c+0}')"
echo "EXPECT_SHARD_PROCS: $EXPECT  (mode=$HUNT_MODE)"
echo "CAFFEINATE: $(pgrep -x caffeinate 2>/dev/null | tr '\n' ' ' || echo none)"

if [[ -f found_wallets_capital.jsonl ]]; then
  echo "CAPITAL_HITS: $(wc -l < found_wallets_capital.jsonl | tr -d ' ')"
else
  echo "CAPITAL_HITS: 0"
fi
if [[ -f found_wallets_activity.jsonl ]]; then
  echo "ACTIVITY_HITS: $(wc -l < found_wallets_activity.jsonl | tr -d ' ')"
else
  echo "ACTIVITY_HITS: 0"
fi
if [[ -f activity_seeds.jsonl ]]; then
  echo "ACTIVITY_SEEDS: $(wc -l < activity_seeds.jsonl | tr -d ' ')"
else
  echo "ACTIVITY_SEEDS: 0"
fi
if [[ -f capital_seeds.jsonl ]]; then
  echo "CAPITAL_SEEDS: $(wc -l < capital_seeds.jsonl | tr -d ' ')"
else
  echo "CAPITAL_SEEDS: 0"
fi

export HUNT_MODE
PY="${PYTHON:-.venv/bin/python}"
if [[ ! -x "$PY" ]]; then
  PY=python3
fi

"$PY" - <<'PY'
import json
import os
import re
import subprocess
from collections import defaultdict

from seed_hunter_async import entropy_index_to_phrase

hunt_mode = os.environ.get("HUNT_MODE", "sequential")
if hunt_mode == "sequential":
    ALL_SHARDS = [f"seq_{i}" for i in range(16)]
elif hunt_mode == "random":
    ALL_SHARDS = [f"rand_{i}" for i in range(16)]
elif hunt_mode == "hybrid":
    ALL_SHARDS = [f"univ_{i}" for i in range(8)] + [f"rand_{i}" for i in range(16)]
else:
    ALL_SHARDS = ["low_fwd", "low_rev", "high_fwd", "high_rev"]
allowed = set(ALL_SHARDS)

walk_rates = defaultdict(float)
rpc_rates = defaultdict(float)

for name in sorted(os.listdir(".")):
    if not (name.startswith("shard_") and name.endswith(".log")):
        continue
    key = name.split("_w")[0].replace("shard_", "")
    if key not in allowed:
        continue
    try:
        o = subprocess.check_output(["tail", "-c", "1200", name], stderr=subprocess.DEVNULL)
    except Exception:
        continue
    text = o.decode("utf-8", errors="ignore")
    m_walk = re.findall(r"walk_rate=([0-9.]+)", text)
    m_rpc = re.findall(r"rpc_rate=([0-9.]+)", text)
    if m_walk:
        walk_rates[key] += float(m_walk[-1])
    if m_rpc:
        rpc_rates[key] += float(m_rpc[-1])

agg_walk = sum(walk_rates.values())
agg_rpc = sum(rpc_rates.values())
seq_rpc = sum(rpc_rates[k] for k in rpc_rates if k.startswith(("seq_", "univ_")))
rand_rpc = sum(rpc_rates[k] for k in rpc_rates if k.startswith("rand_"))
print(f"AGG_WALK_RATE: {agg_walk:.2f} indices/s")
print(f"AGG_RPC_RATE:  {agg_rpc:.2f} phrases/s  (seq={seq_rpc:.2f}/s  rand={rand_rpc:.2f}/s)")

print("")
print("=== LIVE WORKERS (16 unique-words workers) ===")

statuses = []
for shard in ALL_SHARDS:
    for i in range(16):
        st = f"shard_{shard}_w{i}.status.json"
        pt = f"shard_{shard}_w{i}.txt"
        if os.path.exists(st):
            try:
                statuses.append(json.load(open(st, encoding="utf-8")))
                continue
            except Exception:
                pass
        if os.path.exists(pt):
            try:
                idx = int(open(pt, encoding="utf-8").read().strip())
            except Exception:
                continue
            try:
                phrase = entropy_index_to_phrase(idx, 12)
            except Exception as e:
                phrase = f"(decode error: {e})"
            statuses.append(
                {
                    "shard": shard,
                    "worker_id": i,
                    "idx": idx,
                    "phrase": phrase,
                    "rpc_checked": None,
                    "walked": None,
                    "skipped_unique": None,
                    "rpc_rate": None,
                    "walk_rate": None,
                }
            )

total_rpc = 0
total_walk = 0
total_skip = 0
for d in statuses:
    shard = d.get("shard")
    wid = d.get("worker_id")
    idx = d.get("idx")
    phrase = d.get("phrase") or "?"
    rpc_n = d.get("rpc_checked")
    walk_n = d.get("walked")
    skip_n = d.get("skipped_unique")
    if isinstance(rpc_n, int):
        total_rpc += rpc_n
    if isinstance(walk_n, int):
        total_walk += walk_n
    if isinstance(skip_n, int):
        total_skip += skip_n
    extra = ""
    if rpc_n is not None:
        extra = (
            f"  walked={walk_n:,} rpc_checked={rpc_n:,} skipped={skip_n:,} "
            f"walk_rate={d.get('walk_rate')} rpc_rate={d.get('rpc_rate')}"
        )
    print(f"[{shard} w{wid}] idx={idx:,}{extra}")
    print(f"         phrase: {phrase}")

if total_walk or total_rpc:
    print("")
    print(
        f"SESSION_TOTALS: walked={total_walk:,}  rpc_checked={total_rpc:,}  skipped_unique={total_skip:,}"
    )
PY
