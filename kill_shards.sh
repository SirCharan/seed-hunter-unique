#!/bin/bash
# Stop all seed_shard python workers (not unrelated python or wrapper shells).
set -uo pipefail
cd "$(dirname "$0")"
ps -C python,python3 -o pid=,args= 2>/dev/null | awk '/seed_shard\.py --shard / {print $1}' | while read -r pid; do
  kill "$pid" 2>/dev/null || true
done
sleep 1
left=$(ps -C python,python3 -o args= 2>/dev/null | grep -cF -- 'seed_shard.py --shard ' || true)
echo "seed_shard remaining: ${left}"
