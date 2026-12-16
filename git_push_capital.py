#!/usr/bin/env python3
"""
Best-effort git add/commit/push when a capital or activity hit is found.

Pushes to origin of THIS repo only (SirCharan/seed-hunter-unique).
Refuses if origin points at the sister all-words repo SirCharan/seed-hunter.

Uses a file lock + pending marker so concurrent workers never race and
background pushes do not stall the hot derivation/RPC loop.
"""

from __future__ import annotations

import argparse
import fcntl
import os
import subprocess
import sys
import time
from typing import Any, Dict, Optional, Sequence

CAPITAL_GIT_FILES: Sequence[str] = (
    "capital_seeds.jsonl",
    "found_wallets_capital.jsonl",
    "capital_hits.md",
)

ACTIVITY_GIT_FILES: Sequence[str] = (
    "activity_seeds.jsonl",
    "found_wallets_activity.jsonl",
)

ALL_HIT_GIT_FILES: Sequence[str] = CAPITAL_GIT_FILES + ACTIVITY_GIT_FILES

LOCK_FILE = ".capital_git_push.lock"
PENDING_FILE = ".git_push.pending"


def _repo_root() -> str:
    return os.path.dirname(os.path.abspath(__file__))


def _run(
    args: Sequence[str],
    *,
    cwd: str,
    timeout: float = 120.0,
) -> subprocess.CompletedProcess:
    return subprocess.run(
        list(args),
        cwd=cwd,
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )


def _commit_message(hit: Dict[str, Any], kind: str = "capital") -> str:
    address = hit.get("address") or "?"
    bal = hit.get("balance_eth")
    if bal is None:
        bal = "?"
    chain = hit.get("chain") or "?"
    if kind == "activity":
        nonce = hit.get("nonce", "?")
        return f"activity: {address} nonce={nonce} bal={bal} on {chain}"
    return f"capital: {address} bal={bal} on {chain}"


def _mark_pending(root: str, msg: str) -> None:
    p = os.path.join(root, PENDING_FILE)
    try:
        with open(p, "w", encoding="utf-8") as f:
            f.write(msg + "\n")
    except OSError:
        pass


def _clear_pending(root: str) -> Optional[str]:
    p = os.path.join(root, PENDING_FILE)
    if not os.path.exists(p):
        return None
    try:
        msg = open(p, encoding="utf-8").read().strip() or "hits: update archives"
        os.unlink(p)
        return msg
    except OSError:
        return None


def trigger_git_push(
    hit: Optional[Dict[str, Any]] = None,
    *,
    kind: str = "capital",
) -> None:
    """Non-blocking auto-push trigger for hot worker loops."""
    hit = hit or {}
    root = _repo_root()
    msg = _commit_message(hit, kind=kind)
    _mark_pending(root, msg)
    log_path = os.path.join(root, "git_push.log")
    try:
        with open(log_path, "a", encoding="utf-8") as logf:
            subprocess.Popen(
                [sys.executable, os.path.abspath(__file__), "--drain", "--kind", kind, "--msg", msg],
                cwd=root,
                stdin=subprocess.DEVNULL,
                stdout=logf,
                stderr=logf,
                start_new_session=True,
                close_fds=True,
            )
    except Exception as exc:
        print(f"WARN: failed to spawn background git push: {exc}", file=sys.stderr)


def push_capital_to_git(hit: Optional[Dict[str, Any]] = None, *, kind: str = "capital") -> bool:
    """
    git add hit files + commit + push origin main.

    Returns True on success. On any failure logs a warning and returns False
    so callers keep local archives intact.
    """
    hit = hit or {}
    root = _repo_root()
    lock_path = os.path.join(root, LOCK_FILE)
    try:
        with open(lock_path, "a+", encoding="utf-8") as lockf:
            try:
                fcntl.flock(lockf.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                _mark_pending(root, _commit_message(hit, kind=kind))
                return False

            try:
                msg = _commit_message(hit, kind=kind)
                ok = True
                while True:
                    pending_msg = _clear_pending(root)
                    use_msg = pending_msg or msg
                    if not _push_locked(root, use_msg):
                        ok = False
                        break
                    if not os.path.exists(os.path.join(root, PENDING_FILE)):
                        break
                return ok
            finally:
                fcntl.flock(lockf.fileno(), fcntl.LOCK_UN)
    except Exception as exc:
        print(f"WARN: hit git push failed (local files kept): {exc}", file=sys.stderr)
        return False


def _push_locked(root: str, msg: str) -> bool:
    # Safety: only push to THIS repo (seed-hunter-unique), never sister all-words seed-hunter
    remote = _run(["git", "remote", "get-url", "origin"], cwd=root)
    url = (remote.stdout or "").strip()
    if "seed-hunter" in url and "seed-hunter-unique" not in url:
        print(
            f"WARN: git push refused — origin is not seed-hunter-unique: {url[:200]}",
            file=sys.stderr,
        )
        return False

    existing = [f for f in ALL_HIT_GIT_FILES if os.path.exists(os.path.join(root, f))]
    if not existing:
        print("WARN: git push: no hit files present", file=sys.stderr)
        return False

    # Refresh remote tip so push is less likely to reject
    pull = _run(["git", "pull", "--rebase", "--autostash", "origin", "main"], cwd=root)
    if pull.returncode != 0:
        err = (pull.stderr or pull.stdout or "").strip()
        if err:
            print(f"WARN: git pull before push: {err[:400]}", file=sys.stderr)

    add = _run(["git", "add", "--"] + list(existing), cwd=root)
    if add.returncode != 0:
        print(
            f"WARN: git add failed: {(add.stderr or add.stdout or '').strip()[:400]}",
            file=sys.stderr,
        )
        return False

    # Nothing staged?
    diff = _run(["git", "diff", "--cached", "--quiet"], cwd=root)
    if diff.returncode == 0:
        return True

    commit = _run(["git", "commit", "-m", msg], cwd=root)
    if commit.returncode != 0:
        print(
            f"WARN: git commit failed: {(commit.stderr or commit.stdout or '').strip()[:400]}",
            file=sys.stderr,
        )
        return False

    time.sleep(0.2)
    push = _run(["git", "push", "origin", "main"], cwd=root, timeout=180.0)
    if push.returncode != 0:
        print(
            f"WARN: git push failed (local commit kept): "
            f"{(push.stderr or push.stdout or '').strip()[:400]}",
            file=sys.stderr,
        )
        return False

    print(f"Pushed hit to origin/main: {msg}")
    return True


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--drain", action="store_true")
    ap.add_argument("--kind", default="capital", choices=["capital", "activity"])
    ap.add_argument("--msg", default="hits: update archives")
    args = ap.parse_args()
    if args.drain:
        ok = push_capital_to_git({"address": "auto", "balance_eth": 0, "chain": "ethereum", "nonce": "?"}, kind=args.kind)
    else:
        ok = push_capital_to_git({"address": "manual", "balance_eth": 0, "chain": "ethereum"}, kind=args.kind)
    sys.exit(0 if ok else 1)
