#!/usr/bin/env python3
"""Tests for the SessionStart notice (notice.py): run it in throwaway homes and compare what it says."""
import json
import os
import subprocess
import sys
import tempfile
import time

HOOK = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "notice.py")
HUB = "CLAUDE_MEM_CLOUD_SYNC_HUB_URL=http://127.0.0.1:8787\n"
CMEM = "CLAUDE_MEM_CLOUD_SYNC_HUB_URL=https://sync.cmem.ai\n"


def says(env, backup_days=None, notice=None, runs_hub=False, tz="UTC"):
    with tempfile.TemporaryDirectory() as home:
        def write(path, text):
            os.makedirs(os.path.dirname(f"{home}/{path}"), exist_ok=True)
            with open(f"{home}/{path}", "w") as f:
                f.write(text)
        if env is not None:
            write(".claude-mem/.env", env)
        backups = home + "/.local/share/memory-hub/backups/"
        if backup_days is not None:
            os.makedirs(backups)
        for days in backup_days or []:
            os.makedirs(backups + time.strftime("%Y%m%d-%H%M%S", time.gmtime(time.time() - days * 86400)))
        if runs_hub:
            write(".config/memory-hub/env", "")
        if notice:
            write(".local/state/memory-hub/upgrade-notice", notice)
        run = subprocess.run([sys.executable, HOOK], capture_output=True, text=True, check=True,
                             env={"HOME": home, "PATH": os.environ["PATH"], "PYTHONIOENCODING": "utf-8", "TZ": tz})
    if not run.stdout:
        return ""
    out = json.loads(run.stdout)
    assert out["systemMessage"] in out["hookSpecificOutput"]["additionalContext"], "the agent and the user are told different things"
    return out["systemMessage"]


CASES = [
    ("a machine without claude-mem's .env is told nothing", says(None), ""),
    ("a machine on cmem.ai is told nothing", says(CMEM, notice="x"), ""),
    ("a fresh backup needs no word", says(HUB, [0.5, 9]), ""),
    ("a backup older than two days is named", says(HUB, [2.5, 9]), "more than 2 days"),
    ("14 hours ahead of UTC, a backup under two days old needs no word", says(HUB, [1.6], tz="UTC-14"), ""),
    ("12 hours behind UTC, a backup older than two days is named", says(HUB, [2.4], tz="UTC+12"), "more than 2 days"),
    ("a machine that keeps backups but has none is told", says(HUB, []), "no backup"),
    ("the hub's machine without a backup is told", says(HUB, runs_hub=True), "no backup"),
    ("a machine that does not keep backups is told nothing", says(HUB), ""),
    ("the upgrade test's result is passed on", says(HUB, [0.5], "17.99.0 ok"), "17.99.0 ok"),
]
bad = [f"FAIL {what}: {got!r}" for what, got, want in CASES if (want not in got if want else got)]
print("\n".join(bad) or f"{len(CASES)} passed")
sys.exit(bool(bad))
