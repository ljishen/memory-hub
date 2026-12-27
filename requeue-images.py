#!/usr/bin/env python3
"""Send this machine's images to the hub again, once, after the machine moved to it from cmem.ai.

claude-mem never uploads an image twice, and cmem.ai has them already; those still waiting when the
account changed it cancels (upload_error 'account_switched', since 17.20.9). This marks the images this
machine captured as not uploaded; the running claude-mem worker then sends them within minutes.
Running it again is harmless: the hub answers a repeated image as it did the first time.
"""
import json
import os
import sqlite3
import sys
from datetime import datetime

data = os.path.expanduser(os.environ.get("CLAUDE_MEM_DATA_DIR") or "~/.claude-mem")
env = os.path.join(data, ".env")

origin = ""
if os.path.exists(env):
    for line in open(env):
        key, _, value = line.strip().partition("=")
        if key == "CMEM_PRO_ORIGIN":
            origin = value.strip("\"'")
if not origin or "cmem.ai" in origin:
    sys.exit(f"{env} does not set CMEM_PRO_ORIGIN to the hub, so the images would go to cmem.ai again")

# The worker reads the address when it starts (upstream DatabaseManager.ts), so one from before the
# line was written would send them to cmem.ai and mark them as uploaded.
try:
    started = json.load(open(os.path.join(data, "worker.pid")))["startedAt"]
except FileNotFoundError:
    started = None   # the next worker reads the new address
if started and datetime.fromisoformat(started.replace("Z", "+00:00")).timestamp() < os.path.getmtime(env):
    sys.exit(f"the claude-mem worker started before {env} last changed; run `npx claude-mem restart` first")

db = sqlite3.connect(f"file:{data}/claude-mem.db?mode=rw", uri=True, timeout=60)
with db:
    count = db.execute(
        "UPDATE media_attachments SET upload_state = 'pending', upload_retry_at = 0, upload_error = NULL"
        " WHERE origin = 'native' AND state = 'ready'"
        " AND (upload_state = 'uploaded' OR upload_error = 'account_switched')").rowcount
print(f"{count} images will be sent to {origin}")
