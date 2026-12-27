#!/usr/bin/env python3
"""SessionStart hook: say when the memory hub needs the user (docs/operations.md, Reminders).

Only on a machine whose claude-mem syncs with the hub: a sync that keeps failing (claude-mem says
so too, but with cmem.ai's remedies), a backup that has stopped, the weekly upgrade test's result.
Tests: test/notice.py.
"""
import calendar
import json
import os
import re
import time

HOME = os.path.expanduser("~")
STATE = os.path.join(os.environ.get("XDG_STATE_HOME") or f"{HOME}/.local/state", "memory-hub")
BACKUPS = f"{HOME}/.local/share/memory-hub/backups"
MAX_AGE_DAYS = 2
MAX_FAILING_MINUTES = 15


def read(path):
    try:
        with open(path) as f:
            return f.read()
    except OSError:
        return ""


def notices():
    hub = re.search(r"^CLAUDE_MEM_CLOUD_SYNC_HUB_URL=(\S+)", read(f"{HOME}/.claude-mem/.env"), re.M)
    if not hub or "cmem.ai" in hub[1]:
        return []
    found = []
    try:
        health = json.loads(read(f"{HOME}/.claude-mem/sync-health.json"))
        # A refused token pauses the sync at once, without a time.
        since = 0 if health["state"] == "auth_paused" else health["failingSinceAt"]
        if health["state"] != "ok" and time.time() - since / 1000 > MAX_FAILING_MINUTES * 60:
            found.append(f"claude-mem on this machine does not sync with memory-hub. To see why: {os.path.dirname(os.path.abspath(__file__))}/hub.sh check")
    except (ValueError, KeyError, TypeError):
        pass   # claude-mem's own file: absent before the first sync, and its format can change
    # Backups are kept where the hub runs (it has the env file) and where hub.sh copied them before.
    keeps = os.path.isdir(BACKUPS) or os.path.isfile(f"{HOME}/.config/memory-hub/env")
    # The name is the time of the backup, in UTC; the time of the directory is when it was copied here.
    # user-id is the last file rsync copies: without it the copy stopped partway.
    names = [n for n in os.listdir(BACKUPS) if re.fullmatch(r"\d{8}-\d{6}", n) and os.path.isfile(f"{BACKUPS}/{n}/user-id")] if os.path.isdir(BACKUPS) else []
    newest = max(names, default=None)
    if keeps and newest is None:
        found.append("memory-hub has no backup on this machine.")
    elif newest and time.time() - calendar.timegm(time.strptime(newest, "%Y%m%d-%H%M%S")) > MAX_AGE_DAYS * 86400:
        found.append(f"memory-hub's newest backup on this machine is from {newest[:4]}-{newest[4:6]}-{newest[6:8]}, more than {MAX_AGE_DAYS} days ago.")
    if notice := read(f"{STATE}/upgrade-notice").strip():
        found.append(notice)
    return found


if found := notices():
    text = "\n".join(found)
    print(json.dumps({"systemMessage": text, "hookSpecificOutput": {
        "hookEventName": "SessionStart", "additionalContext": f"Tell the user in your first reply:\n{text}"}}, ensure_ascii=False))
