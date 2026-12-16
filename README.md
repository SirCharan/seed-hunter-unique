# seed-hunter-unique

**Unique-words-only** BIP39 seed hunter (`--unique-words` enabled everywhere by default). Any 12-word mnemonic with repeated BIP39 words is rejected before key derivation or RPC.

---

## Architecture & Performance

- **Crypto hot path:** OpenSSL C `hashlib.pbkdf2_hmac` + `hmac.digest` + `coincurve` (`libsecp256k1`) + `Crypto.Hash.keccak` (`~1.19 ms/addr`, ~11× faster than pure-Python `eth_account`).
- **Pipelined batches:** Batch `N+1` derivation overlaps asynchronously with Batch `N` JSON-RPC (`batch=250` addresses = 500 RPC calls per request on fast `blxrbdn` + `publicnode` endpoints).
- **Worker modes (`HUNT_MODE`):**
  - **`sequential` (Linux Adaptive VM default, 16 workers):** `seq_0`–`seq_15` (16 equally spaced sequential `1/16` slices covering the entire `2^128` universe disjointly, starting past repeated-word prefixes).
  - **`random` (MacBook Air M2 default, `RAND_WORKERS=8`):** `rand_0`–`rand_7` drawing cryptographically random (`secrets.randbelow`) checksum-valid unique-word mnemonics. Never overlaps with the Linux VM.
  - **`hybrid` / `shards`:** optional `8 seq + 8 rand` (`hybrid`) or legacy 4-shard mode (`low_fwd`, `low_rev`, `high_fwd`, `high_rev`).
- **Auto-push to GitHub (`SirCharan/seed-hunter-unique`):**
  - Any **capital hit** (`balance > 0`) or **activity hit** (`nonce > 0`) is written locally under `flock` and automatically committed + pushed in the background by `git_push_capital.py` without blocking workers.
- **Telegram Alerts (`tg_notify.py`):**
  - Every capital or activity hit triggers a non-blocking Telegram alert immediately on the Linux VM (via `@twitterclaude_bot` / `@grokstratzybot` to `chat_id` `1299543958`).
  - Hits found on the MacBook Air M2 auto-push to GitHub and are automatically pulled & alerted on Telegram by the Linux VM's 5-minute watchdog (or set `~/.seed_hunter_tg.env` with `TG_TOKEN=` + `TG_CHAT_ID=` on Mac for instant Mac-side alerts too).

---

## MacBook Air M2 (8 GB RAM) — Install & Run 24/7

For a dedicated, plugged-in M2 MacBook Air (**8 CPU cores: 4P + 4E, 8 GB RAM, fanless**), **`8` random workers (`RAND_WORKERS=8`)** is the safe default (~600 MB RAM total, 1 worker per core, leaves ample memory headroom for macOS + networking). You can scale up (`RAND_WORKERS=12`) or down (`RAND_WORKERS=6`) anytime.

### Fresh install (copy-paste into Mac Terminal)

```bash
git clone https://github.com/SirCharan/seed-hunter-unique.git ~/seed-hunter-unique && cd ~/seed-hunter-unique && python3 -m venv .venv && .venv/bin/pip install -U pip && .venv/bin/pip install -r requirements.txt && chmod +x *.sh git_push_capital.py && ./install_mac_launchagent.sh && sudo ./mac_always_on.sh && ./start_mac_primary.sh
```

> **Note:** Keep the charger plugged in and keep the lid open (or slightly ajar / use an HDMI dummy plug) — macOS forces sleep on lid close unless in clamshell mode with an external display/dummy plug.

### Update an existing Mac clone

```bash
cd ~/seed-hunter-unique && git pull origin main && .venv/bin/pip install -r requirements.txt && chmod +x *.sh git_push_capital.py && ./install_mac_launchagent.sh && FORCE_RESTART=1 ./start_mac_primary.sh
```

---

## Manual Commands (Start, Stop, Restart, Status, Logs)

Run all commands from inside the repo directory (`cd ~/seed-hunter-unique`):

| Action | Command (Mac) | Command (Linux) |
|---|---|---|
| **Check live status & speed** | `./status_shards.sh` | `./status_shards.sh` |
| **Start missing workers only** | `./start_mac_primary.sh` | `./start_linux_primary.sh` |
| **Force restart all workers** | `FORCE_RESTART=1 ./start_mac_primary.sh` | `FORCE_RESTART=1 ./start_linux_primary.sh` |
| **Stop all workers** | `./kill_shards.sh` | `./kill_shards.sh` |
| **Change worker count / mode** | `RAND_WORKERS=8 FORCE_RESTART=1 ./start_mac_primary.sh` | `HUNT_MODE=sequential FORCE_RESTART=1 ./start_linux_primary.sh` |
| **Run watchdog manually** | `./ensure_alive.sh && tail -n 10 ensure_alive.log` | `./ensure_alive.sh && tail -n 10 ensure_alive.log` |
| **Watch live worker output** | `tail -f shard_rand_0_w0.log` | `tail -f shard_seq_0_w0.log` |
| **View found hits** | `cat capital_seeds.jsonl activity_seeds.jsonl` | `cat capital_seeds.jsonl activity_seeds.jsonl` |
| **Watchdog / LaunchAgent status** | `launchctl list \| grep seedhunter` | `crontab -l` |

---

## Keep-Alive (Never Stops)

- **macOS (`install_mac_launchagent.sh`):** Installs `~/Library/LaunchAgents/com.seedhunter.unique.plist` (`RunAtLoad=true`, `StartInterval=300`), which runs `ensure_alive.sh` on login/reboot and every 5 minutes. It restarts dead workers, kills & restarts any worker whose log hasn't updated in 15 minutes (`STALE_LOG_SEC=900`), and ensures `caffeinate -dims` is running.
  - To disable auto-restart on Mac: `./install_mac_launchagent.sh --uninstall && ./kill_shards.sh`
- **Linux (`crontab`):**
  ```cron
  */5 * * * * /home/ubuntu/seed-hunter-unique/ensure_alive.sh
  @reboot sleep 60 && /home/ubuntu/seed-hunter-unique/ensure_alive.sh
  0 3 * * * /usr/sbin/logrotate -s /home/ubuntu/seed-hunter-unique/.logrotate.status /home/ubuntu/seed-hunter-unique/seed-hunter.logrotate
  ```

---

## Troubleshooting

1. **Workers stopped or `SHARD_PROCS` is below target**
   ```bash
   cd ~/seed-hunter-unique
   ./ensure_alive.sh
   tail -n 20 ensure_alive.log
   ./status_shards.sh
   ```
   If still stuck, force a clean restart:
   ```bash
   ./kill_shards.sh && FORCE_RESTART=1 ./start_mac_primary.sh
   ```

2. **`AGG_RPC_RATE` is `0` or logs show HTTP 429 / connection errors**
   - Public RPC endpoints occasionally rate-limit one IP. Override or add your own fast Ethereum RPC (e.g., Alchemy/Infura/QuickNode/private node):
     ```bash
     RPC_URLS_ETHEREUM="https://your-rpc-1,https://eth.rpc.blxrbdn.com" FORCE_RESTART=1 ./start_mac_primary.sh
     ```
   - Or lower batch/RPS pressure slightly:
     ```bash
     BATCH_SIZE=100 RPC_RPS=15 FORCE_RESTART=1 ./start_mac_primary.sh
     ```

3. **`coincurve` fails to install on macOS**
   - Install Xcode Command Line Tools + Homebrew dependencies first:
     ```bash
     xcode-select --install
     brew install autoconf automake libtool pkg-config
     .venv/bin/pip install --upgrade pip wheel && .venv/bin/pip install -r requirements.txt
     ```

4. **Auto-push to GitHub fails (`403` / auth error in `git_push.log`)**
   - Ensure GitHub CLI is authenticated as **`SirCharan`** (the repo owner), or set a repo-local credential helper:
     ```bash
     gh auth status
     gh auth login   # sign in as SirCharan if needed
     .venv/bin/python git_push_capital.py --drain --kind activity
     ```
   - Local files (`capital_seeds.jsonl`, `activity_seeds.jsonl`) are always preserved even if `git push` fails.

5. **Mac sleeps when lid is closed**
   - Re-run `sudo ./mac_always_on.sh`, keep AC power attached, and either leave the lid slightly open or plug in an HDMI/USB-C dummy display adapter.

6. **MacBook Air runs too hot / throttles**
   - Drop from 8 workers to 6 or 4:
     ```bash
     RAND_WORKERS=6 FORCE_RESTART=1 ./start_mac_primary.sh
     ```

---

## Sister Repo Notice
- `SirCharan/seed-hunter-unique` (this repo): unique-words-only hunt (`--unique-words`).
- `SirCharan/seed-hunter`: legacy all-words repo. Do not merge progress files across repos.
