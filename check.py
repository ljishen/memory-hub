#!/usr/bin/env python3
"""What `hub.sh check` prints: one line for each part of the sync, and what to do when it fails.

Read-only. Arguments: the hub's env file (only its machine has one) and the backup directory.
"""
import calendar
import http.client
import json
import os
import re
import subprocess
import sys
import time
import urllib.request
from datetime import datetime

HUB_ENV, BACKUPS = sys.argv[1:3]
MEM = os.path.expanduser("~/.claude-mem")
HUB_SH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "hub.sh")
HERE = os.path.exists(HUB_ENV)
CONNECT = "run: hub.sh connect" + (" --here" if HERE else "")
failed = False


def report(ok, what, fix=""):
    global failed
    failed = failed or not ok
    print(f"{'ok  ' if ok else 'BAD '} {what}" + (f"\n       -> {fix}" if not ok else ""))


UNREADABLE = (OSError, ValueError, KeyError, http.client.HTTPException)


def read_settings(path):
    if not os.path.exists(path):
        return {}
    with open(path) as f:
        return dict(re.findall(r"^(\w+)=(.*)$", f.read(), re.M))


def get(url):
    # Never through a proxy: both addresses are on this machine. The worker itself waits up to 20 s
    # for the hub before it answers (upstream CloudSync.ts).
    with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(url, timeout=30) as answer:
        data = json.load(answer)
        if not isinstance(data, dict):
            raise ValueError("expected a JSON object")
        return data


if HERE:
    ps = subprocess.run([HUB_SH, "compose", "ps", "--format", "{{.Service}} {{.Health}}"], capture_output=True, text=True)
    up = sorted(ps.stdout.split("\n"))
    report({"app healthy", "db healthy"} <= set(up), f"containers: {', '.join(filter(None, up)) or ps.stderr.strip() or 'none running'}",
           "run: hub.sh up (with MEMORY_HUB_NO_BUILD=1 where Docker cannot download); then: hub.sh compose logs --tail 50")

settings = read_settings(f"{MEM}/.env")
url = settings.get("CLAUDE_MEM_CLOUD_SYNC_HUB_URL", "")
complete = url.startswith("http://127.0.0.1:") and settings.get("CMEM_PRO_ORIGIN") == url and all(
    settings.get(f"CLAUDE_MEM_CLOUD_SYNC_{key}") for key in ("TOKEN", "USER_ID"))
if HERE and "127.0.0.1" not in url:
    print("     claude-mem on this machine does not use the hub; if it should: hub.sh connect --here")
else:
    report(complete, "claude-mem's settings point to the hub", CONNECT)

if HERE:
    url = f"http://127.0.0.1:{read_settings(HUB_ENV).get('MEMORY_HUB_PORT', '8787')}"
hub_version = None
if HERE or complete:
    try:
        healthy = get(f"{url}/health").get("ok") is True
    except UNREADABLE:
        healthy = False
    report(healthy, f"the hub answers on {url}", "run: hub.sh up" if HERE else
           "systemctl --user status memory-hub-tunnel; if the tunnel runs, look at the hub on its own machine")

    if healthy:
        try:
            build = get(f"{url}/version")
        except UNREADABLE:
            build = {}
        with open(os.path.join(os.path.dirname(HUB_SH), "upstream-commit")) as f:
            expected = f.read().strip()
        hub_version = build.get("version")
        commit = build.get("commit")
        report(bool(hub_version) and commit == expected, f"hub build: {hub_version or 'unknown'} ({commit or 'unknown'})",
               f"clone expects {expected}. Compare both ends and upgrade the older one only (docs/operations.md, Upgrading)")

if complete:
    try:
        with open(f"{MEM}/worker.pid") as f:
            worker = json.load(f)
        started = datetime.fromisoformat(worker["startedAt"].replace("Z", "+00:00")).timestamp()
        api = f"http://127.0.0.1:{worker['port']}/api"
        status = get(f"{api}/sync/status")
    except UNREADABLE:
        status = None
    report(status is not None, "the claude-mem worker answers", "run: npx claude-mem start")
    if status is not None:
        if hub_version:
            try:
                version = get(f"{api}/version").get("version")
            except UNREADABLE:
                version = None
            report(version == hub_version, f"worker version: {version or 'unknown'} (hub: {hub_version})",
                   "align claude-mem with the hub and restart the worker (docs/operations.md, Upgrading)")
        # It reads the settings only when it starts; until then it syncs with the old service.
        report(started >= os.path.getmtime(f"{MEM}/.env"), "the worker uses these settings", CONNECT)
        hub, sync, health = (status.get(key) or {} for key in ("hub", "sync", "health"))
        error = (status.get("authError") or status.get("lastError") or hub.get("error")
                 or (sync.get("download") or {}).get("lastError") or health.get("message"))
        report(bool(status.get("configured") and hub.get("reachable")) and health.get("state") == "ok" and not error,
               f"sync: {sync.get('state', 'unknown')}" + (f", {error}" if error else ""),
               f"when the hub was away, the worker tries again by itself within 10 minutes; not to wait, or if it stays so, {CONNECT}")
        print(f"     waiting to be sent: {sum((status.get('pending') or {}).values())} records")
        aside = [status.get(key) or {} for key in ("quarantine", "pullQuarantine")]
        report(not any(a.get("count") for a in aside), f"records set aside because they do not sync: {sum(a.get('count', 0) for a in aside)}",
               "the latest reason: " + "; ".join(str(a.get("latestReason")) for a in aside if a.get("count")))

if HERE or os.path.isdir(BACKUPS):
    # user-id is the last file rsync copies: without it the copy stopped partway.
    names = [n for n in os.listdir(BACKUPS) if re.fullmatch(r"\d{8}-\d{6}", n) and os.path.isfile(f"{BACKUPS}/{n}/user-id")] if os.path.isdir(BACKUPS) else []
    newest = max(names, default=None)
    if newest is None:
        report(False, "no backup", "run: hub.sh backup" if HERE else "run: hub.sh pull memory-hub")
    else:
        size = sum(e.stat().st_size for e in os.scandir(f"{BACKUPS}/{newest}"))
        age = (time.time() - calendar.timegm(time.strptime(newest, "%Y%m%d-%H%M%S"))) / 86400
        report(age < 2, f"newest of {len(names)} backups: {newest}, {size / 1e6:.1f} MB, {max(age, 0):.1f} days old",
               "is the daily job there? crontab -l on the hub's machine, systemctl --user list-timers on this one")
sys.exit(failed)
