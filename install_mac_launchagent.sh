#!/bin/bash
# Install a macOS LaunchAgent so ensure_alive.sh runs at login/reboot and every 5 minutes.
# Usage:
#   ./install_mac_launchagent.sh
#   ./install_mac_launchagent.sh --uninstall
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
PLIST="${HOME}/Library/LaunchAgents/com.seedhunter.unique.plist"
LABEL="com.seedhunter.unique"

if [[ "${1:-}" == "--uninstall" ]]; then
  launchctl unload "$PLIST" 2>/dev/null || true
  rm -f "$PLIST"
  echo "Removed LaunchAgent: $PLIST"
  exit 0
fi

mkdir -p "${HOME}/Library/LaunchAgents"
chmod +x "${REPO_DIR}/ensure_alive.sh" "${REPO_DIR}/start_mac_primary.sh" \
  "${REPO_DIR}/start_linux_primary.sh" "${REPO_DIR}/status_shards.sh" \
  "${REPO_DIR}/kill_shards.sh" "${REPO_DIR}/load_api_keys.sh" 2>/dev/null || true

cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>${REPO_DIR}/ensure_alive.sh</string>
  </array>
  <key>WorkingDirectory</key>
  <string>${REPO_DIR}</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    <key>HUNT_MODE</key>
    <string>${HUNT_MODE:-random}</string>
    <key>RAND_WORKERS</key>
    <string>${RAND_WORKERS:-12}</string>
  </dict>
  <key>RunAtLoad</key>
  <true/>
  <key>StartInterval</key>
  <integer>300</integer>
  <key>StandardOutPath</key>
  <string>${REPO_DIR}/launchd_stdout.log</string>
  <key>StandardErrorPath</key>
  <string>${REPO_DIR}/launchd_stderr.log</string>
</dict>
</plist>
PLIST

launchctl unload "$PLIST" 2>/dev/null || true
launchctl load -w "$PLIST"
echo "Installed and loaded LaunchAgent: $PLIST"
echo "Check anytime: launchctl list | grep seedhunter"
