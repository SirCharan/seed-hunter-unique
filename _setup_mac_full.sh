#!/bin/bash
# One-shot Mac setup for seed-hunter-unique (8 parallel random unique-word checkers for 8 GB M2 Air).
set -euo pipefail

MAC_DIR="${SEED_HUNTER_MAC_DIR:-${HOME}/seed-hunter-unique}"
REPO_URL="https://github.com/SirCharan/seed-hunter-unique.git"

echo "=== Mac seed-hunter-unique setup (${MAC_DIR}) ==="
if [[ -d "${MAC_DIR}/.git" ]]; then
  cd "$MAC_DIR"
  git pull --ff-only origin main || git pull --rebase origin main
else
  git clone "$REPO_URL" "$MAC_DIR"
  cd "$MAC_DIR"
fi

chmod +x ./*.sh git_push_capital.py 2>/dev/null || true

if [[ ! -x .venv/bin/python ]]; then
  python3 -m venv .venv
fi
.venv/bin/pip install -U pip
.venv/bin/pip install -r requirements.txt

./install_mac_launchagent.sh
FORCE_RESTART=1 ./start_mac_primary.sh
sleep 5
./status_shards.sh
echo ""
echo "Optional one-time power policy (keeps Mac awake on charger):"
echo "  sudo ./mac_always_on.sh"
