#!/bin/bash
# Stop all seed_shard python workers (portable macOS + Linux, avoids killing wrapper shells).
set -uo pipefail
cd "$(dirname "$0")"
ps -eo pid=,args= 2>/dev/null | awk '/python/ && /seed_shard\.py --shard / {print $1}' | while read -r pid; do
  kill "$pid" 2>/dev/null || true
done
sleep 1
left=$(ps -eo args= 2>/dev/null | awk '/python/ && /seed_shard\.py --shard / {c++} END {print c+0}')
echo "seed_shard remaining: ${left}"
