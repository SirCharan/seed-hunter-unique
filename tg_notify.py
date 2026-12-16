#!/usr/bin/env python3
"""
Best-effort Telegram hit notifier for seed-hunter-unique (stdlib only).

Alerts on BOTH capital (balance > 0) and activity (nonce > 0) hits,
deduplicated via .tg_notified.json so local + remote (Mac) hits notify once.
"""

from __future__ import annotations

import argparse
import fcntl
import json
import os
import socket
import subprocess
import sys
import urllib.parse
import urllib.request
from typing import Any, Dict, Optional, Set, Tuple

STATE_FILE = ".tg_notified.json"
STATE_LOCK = ".tg_notified.lock"

ENV_CANDIDATES = (
    os.path.expanduser("~/.seed_hunter_tg.env"),
    os.path.expanduser("~/reading-bot/session.env"),
    os.path.expanduser("~/stratzygrokbot/session.env"),
)


def _repo_root() -> str:
    return os.path.dirname(os.path.abspath(__file__))


def _load_tg_creds() -> Tuple[Optional[str], Optional[str]]:
    tok = os.getenv("SEED_HUNTER_TG_TOKEN") or os.getenv("TG_TOKEN") or os.getenv("TELEGRAM_BOT_TOKEN")
    cid = os.getenv("SEED_HUNTER_TG_CHAT_ID") or os.getenv("TG_CHAT_ID") or os.getenv("OWNER_CHAT_ID")
    if tok and cid:
        return tok.strip(), cid.strip()

    for path in ENV_CANDIDATES:
        if not os.path.exists(path):
            continue
        vals: Dict[str, str] = {}
        try:
            with open(path, encoding="utf-8") as f:
                for line in f:
                    line = line.strip()
                    if not line or line.startswith("#") or "=" not in line:
                        continue
                    k, v = line.split("=", 1)
                    vals[k.strip()] = v.strip().strip('"').strip("'")
        except OSError:
            continue
        t = vals.get("SEED_HUNTER_TG_TOKEN") or vals.get("TG_TOKEN") or vals.get("TELEGRAM_BOT_TOKEN")
        c = vals.get("SEED_HUNTER_TG_CHAT_ID") or vals.get("TG_CHAT_ID") or vals.get("OWNER_CHAT_ID")
        if t and c:
            return t, c
    return None, None


def _hit_key(hit: Dict[str, Any], kind: str) -> str:
    addr = str(hit.get("address") or "?").lower()
    chain = str(hit.get("chain") or "ethereum").lower()
    bal = str(hit.get("balance_eth") or 0)
    nonce = str(hit.get("nonce") or 0)
    return f"{kind}:{chain}:{addr}:{bal}:{nonce}"


def _format_message(hit: Dict[str, Any], kind: str) -> str:
    chain = hit.get("chain") or "ethereum"
    addr = hit.get("address") or "?"
    phrase = hit.get("phrase") or "?"
    bal = hit.get("balance_eth", 0)
    nonce = hit.get("nonce", "?")
    host = socket.gethostname()
    if kind == "capital":
        header = f"CAPITAL HIT [{chain}] bal={bal} ETH (nonce={nonce})"
    else:
        header = f"ACTIVITY HIT [{chain}] nonce={nonce} bal={bal}"
    return (
        f"{header}\n"
        f"Address: {addr}\n"
        f"Phrase: {phrase}\n"
        f"Host: {host}"
    )


def send_telegram_text(text: str) -> bool:
    tok, cid = _load_tg_creds()
    if not tok or not cid:
        return False
    url = f"https://api.telegram.org/bot{tok}/sendMessage"
    data = urllib.parse.urlencode({"chat_id": cid, "text": text}).encode("utf-8")
    req = urllib.request.Request(url, data=data, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            return resp.status == 200
    except Exception as exc:
        print(f"WARN: telegram send failed: {exc}", file=sys.stderr)
        return False


def _load_seen(root: str) -> Set[str]:
    p = os.path.join(root, STATE_FILE)
    if not os.path.exists(p):
        return set()
    try:
        data = json.load(open(p, encoding="utf-8"))
        return set(data) if isinstance(data, list) else set()
    except Exception:
        return set()


def _save_seen(root: str, seen: Set[str]) -> None:
    p = os.path.join(root, STATE_FILE)
    tmp = p + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(sorted(seen), f, indent=2)
    os.replace(tmp, p)


def notify_hit(hit: Dict[str, Any], kind: str = "capital") -> bool:
    """Send Telegram notification once for this hit (deduplicated under flock)."""
    root = _repo_root()
    lock_path = os.path.join(root, STATE_LOCK)
    with open(lock_path, "a+", encoding="utf-8") as lockf:
        fcntl.flock(lockf.fileno(), fcntl.LOCK_EX)
        try:
            seen = _load_seen(root)
            key = _hit_key(hit, kind)
            if key in seen:
                return True
            ok = send_telegram_text(_format_message(hit, kind))
            if ok:
                seen.add(key)
                _save_seen(root, seen)
            return ok
        finally:
            fcntl.flock(lockf.fileno(), fcntl.LOCK_UN)


def sync_and_notify_all(*, pull_remote: bool = True) -> int:
    """Optionally pull origin/main (for Mac hits) and notify any unseen hits."""
    root = _repo_root()
    if pull_remote:
        git_lock = os.path.join(root, ".capital_git_push.lock")
        try:
            with open(git_lock, "a+", encoding="utf-8") as glf:
                fcntl.flock(glf.fileno(), fcntl.LOCK_EX)
                try:
                    subprocess.run(
                        ["git", "pull", "--rebase", "--autostash", "origin", "main"],
                        cwd=root,
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                        timeout=30,
                        check=False,
                    )
                finally:
                    fcntl.flock(glf.fileno(), fcntl.LOCK_UN)
        except Exception:
            pass

    sent = 0
    for kind, fname in (("capital", "capital_seeds.jsonl"), ("activity", "activity_seeds.jsonl")):
        fpath = os.path.join(root, fname)
        if not os.path.exists(fpath):
            continue
        with open(fpath, encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    hit = json.loads(line)
                except Exception:
                    continue
                lock_path = os.path.join(root, STATE_LOCK)
                with open(lock_path, "a+", encoding="utf-8") as lockf:
                    fcntl.flock(lockf.fileno(), fcntl.LOCK_EX)
                    try:
                        seen = _load_seen(root)
                        key = _hit_key(hit, kind)
                        if key in seen:
                            continue
                        if send_telegram_text(_format_message(hit, kind)):
                            seen.add(key)
                            _save_seen(root, seen)
                            sent += 1
                    finally:
                        fcntl.flock(lockf.fileno(), fcntl.LOCK_UN)
    return sent


def trigger_tg_notify(hit: Dict[str, Any], *, kind: str = "capital") -> None:
    """Non-blocking Telegram alert trigger for hot worker loops."""
    root = _repo_root()
    payload = json.dumps(hit, ensure_ascii=False)
    log_path = os.path.join(root, "tg_notify.log")
    try:
        with open(log_path, "a", encoding="utf-8") as logf:
            subprocess.Popen(
                [sys.executable, os.path.abspath(__file__), "--kind", kind, "--hit-json", payload],
                cwd=root,
                stdin=subprocess.DEVNULL,
                stdout=logf,
                stderr=logf,
                start_new_session=True,
                close_fds=True,
            )
    except Exception as exc:
        print(f"WARN: failed to spawn tg_notify: {exc}", file=sys.stderr)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--kind", default="capital", choices=["capital", "activity"])
    ap.add_argument("--hit-json", default=None)
    ap.add_argument("--sync", action="store_true")
    ap.add_argument("--no-pull", action="store_true")
    args = ap.parse_args()
    if args.sync:
        n = sync_and_notify_all(pull_remote=not args.no_pull)
        print(f"tg_notify sync: sent={n}")
        sys.exit(0)
    if args.hit_json:
        h = json.loads(args.hit_json)
        sys.exit(0 if notify_hit(h, kind=args.kind) else 1)
    ap.print_help()
    sys.exit(1)
