#!/usr/bin/env bash
# Test what runs on a client's machine: hub.sh connect and check, the units that find the clone,
# the upgrade trial and the SessionStart notice. No Docker and no network: ssh, systemctl, npx, docker,
# and in the trial curl and git, are fakes. HOME is a throwaway directory.
set -euo pipefail
HUB="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; exit 1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
# Everything below writes to HOME: never the real one.
export HOME=$T/home; mkdir -p "$HOME/.claude-mem" "$T/fake"
unset CLAUDE_MEM_DATA_DIR MEMORY_HUB_ENV MEMORY_HUB_BACKUPS MEMORY_HUB_PROJECT MEMORY_HUB_PORT XDG_STATE_HOME XDG_CONFIG_HOME

python3 -I "$HUB/test/notice.py" || fail "the SessionStart notice"
pass "the SessionStart notice speaks up only when the hub needs the user"

# ---- connect and check --------------------------------------------------------------------------

cat > "$T/serve.py" <<'PY'
import http.server, os, sys
T = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        ok = self.path != "/v1/sync/status" or (self.headers["Authorization"], self.headers["X-User-Id"]) == ("Bearer good", "someone")
        body = open(f"{T}/worker.json", "rb").read() if self.path == "/api/sync/status" else b'{"ok":true}'
        if self.path in ("/version", "/api/version"):
            body = open(T + self.path, "rb").read()
        self.send_response(200 if ok else 401); self.end_headers(); self.wfile.write(body)
    def log_message(self, *args): pass
server = http.server.HTTPServer(("127.0.0.1", 0), H)
open(f"{T}/port.new", "w").write(str(server.server_port)); os.rename(f"{T}/port.new", f"{T}/port")
server.serve_forever()
PY
python3 -I "$T/serve.py" "$T" & server=$!; trap 'kill $server; rm -rf "$T"' EXIT
until [ -s "$T/port" ]; do kill -0 $server || fail "the stand-in hub did not start"; done
port=$(cat "$T/port")
hub_env() { printf 'MEMORY_HUB_PORT=%s\nMEMORY_HUB_USER_ID=someone\nMEMORY_HUB_TOKEN=%s\n' "$port" "$1" > "$T/hub-env"; }
worker() { echo '{"configured": true, "pending": {"observations": 3}, "health": {"state": "ok"}, "hub": {"reachable": '"$1"'}, "sync": {"state": "current"}}' > "$T/worker.json"; }
printf '#!/bin/sh\ncat "%s/hub-env"\n' "$T" > "$T/fake/ssh"
printf '#!/bin/sh\necho "$*" >> "%s/systemctl"\n' "$T" > "$T/fake/systemctl"
printf '#!/bin/sh\necho "$* ${CLAUDE_MEM_CLOUD_SYNC_TOKEN:-clean}" >> "%s/npx"\n' "$T" > "$T/fake/npx"
chmod +x "$T"/fake/*
python3 -I -c 'import sqlite3, sys
sqlite3.connect(sys.argv[1]).executescript("CREATE TABLE media_attachments (upload_state, upload_retry_at, upload_error, origin, state); INSERT INTO media_attachments VALUES (\"uploaded\", 0, NULL, \"native\", \"ready\"), (\"cancelled\", 0, \"account_switched\", \"native\", \"ready\"), (\"cancelled\", 0, NULL, \"replica\", \"ready\");")' "$HOME/.claude-mem/claude-mem.db"
hub() { env -u http_proxy -u HTTP_PROXY PATH="$T/fake:$PATH" CLAUDE_MEM_CLOUD_SYNC_TOKEN=inherited "$@" > "$T/hub.log" 2>&1; }
file=$HOME/.claude-mem/.env

printf 'OTHER_KEY=stays\nCMEM_PRO_ORIGIN=https://cmem.ai' > "$file"; cp "$file" "$T/before"   # no newline at the end
hub_env bad
hub "$HUB/hub.sh" connect && fail "connect accepted a token the hub refuses"
cmp -s "$file" "$T/before" && [ ! -e "$T/npx" ] || fail "a refused token changed claude-mem's settings or stopped its worker"
hub http_proxy=http://proxy.invalid no_proxy=localhost "$HUB/hub.sh" connect && fail "connect ran where a proxy would get the token"
hub_env good; worker true; echo "{\"port\": $port, \"startedAt\": \"2099-01-01T00:00:00Z\"}" > "$HOME/.claude-mem/worker.pid"
hub "$HUB/hub.sh" connect || { cat "$T/hub.log"; fail "connect"; }
hub "$HUB/hub.sh" connect || { cat "$T/hub.log"; fail "connect a second time"; }
mv "$HOME/.claude-mem/worker.pid" "$T/worker.pid"
hub "$HUB/hub.sh" connect && fail "connect reports success although claude-mem's worker did not start"
mv "$T/worker.pid" "$HOME/.claude-mem/worker.pid"
printf 'OTHER_KEY=stays\nCLAUDE_MEM_CLOUD_SYNC_HUB_URL=http://127.0.0.1:%s\nCLAUDE_MEM_CLOUD_SYNC_TOKEN=good\nCLAUDE_MEM_CLOUD_SYNC_USER_ID=someone\nCLAUDE_MEM_CLOUD_SYNC_KEEP_PULLING=true\nCMEM_PRO_ORIGIN=http://127.0.0.1:%s\n' "$port" "$port" > "$T/want"
diff "$T/want" "$file" || fail "connect did not leave the other settings and one copy of its five"
[ "$(stat -c %a "$file")" = 600 ] || fail "other users can read the token in $file"
grep -q good "$T/hub.log" && fail "connect printed the token"
states=$(python3 -I -c 'import sqlite3, sys
print(*(r[0] for r in sqlite3.connect(sys.argv[1]).execute("SELECT upload_state FROM media_attachments ORDER BY rowid")))' "$HOME/.claude-mem/claude-mem.db")
[ "$states" = "pending pending cancelled" ] || fail "connect does not send again exactly this machine's images, those the account change cancelled included: $states"
grep -qx 'claude-mem start clean' "$T/npx" || { cat "$T/npx"; fail "the new worker inherits an old token, which wins over the file"; }
[ "$(cat "$HOME/.config/memory-hub/tunnel")" = "MEMORY_HUB_PORT=$port" ] || fail "the tunnel does not use the hub's port"

mkdir "$T/api"
version() { printf '{"version":"1.0","commit":"%s"}' "$1" > "$T/version"; }
version "$("$HUB/hub.sh" commit)"
echo '{"version":"0.9"}' > "$T/api/version"
hub "$HUB/hub.sh" check && fail "check accepts a running worker older than the hub"
echo '{"version":"1.0"}' > "$T/api/version"
version old
hub "$HUB/hub.sh" check && fail "check accepts a different hub build under the same version"
grep -q 'upgrade the older one only' "$T/hub.log" || fail "a stale clone could prompt a hub downgrade"
echo 'null' > "$T/version"
hub "$HUB/hub.sh" check && fail "check accepts a hub without build information"
grep -q 'the claude-mem worker answers' "$T/hub.log" || fail "missing build information interrupted worker checks"
version "$("$HUB/hub.sh" commit)"
hub "$HUB/hub.sh" check || { cat "$T/hub.log"; fail "check found a fault in a working setup"; }
touch -d 2100-01-01 "$file"
hub "$HUB/hub.sh" check && fail "check passes although the worker started before the settings changed, so it still syncs with the old service"
touch "$file"
worker false
hub "$HUB/hub.sh" check && fail "check passes although the worker cannot reach the hub"
grep -q 'run: hub.sh connect' "$T/hub.log" || { cat "$T/hub.log"; fail "check does not say what to do"; }
rm "$file"
hub "$HUB/hub.sh" check && fail "check passes on a machine that is not connected"
printf '#!/bin/sh\nprintf "app healthy\\ndb healthy\\n"\n' > "$T/fake/docker"; chmod +x "$T/fake/docker"
partial=$T/backups/$(date -u -d '1 hour ago' +%Y%m%d-%H%M%S); mkdir -p "$partial"; echo x > "$partial/hub.dump"
hub MEMORY_HUB_ENV="$T/hub-env" MEMORY_HUB_BACKUPS="$T/backups" "$HUB/hub.sh" check && fail "check takes a copy that stopped partway for a backup"
whole=$T/backups/$(date -u -d '3 hours ago' +%Y%m%d-%H%M%S); mkdir -p "$whole"; echo someone > "$whole/user-id"
hub MEMORY_HUB_ENV="$T/hub-env" MEMORY_HUB_BACKUPS="$T/backups" "$HUB/hub.sh" check || { cat "$T/hub.log"; fail "check finds a fault on a hub's machine whose own claude-mem does not use the hub"; }
hub TZ=UTC-8 MEMORY_HUB_ENV="$T/hub-env" MEMORY_HUB_BACKUPS="$T/backups" "$HUB/hub.sh" check || { cat "$T/hub.log"; fail "check in another time zone"; }
grep -q ' 0\.1 days old' "$T/hub.log" || { cat "$T/hub.log"; fail "check, 8 hours ahead of UTC, does not give a backup made 3 hours ago its age of 0.1 days"; }

# A Docker whose `up` fails until the containers are restarted; $T/health is what `ps` says of them.
cat > "$T/fake/docker" <<SH
#!/bin/sh
case "\$*" in
  *" restart"*) echo healthy > "$T/health" ;;
  *" ps "*) cat "$T/health" ;;
  *" up "*) grep -qx healthy "$T/health" || exit 7 ;;
esac
SH
up() { hub MEMORY_HUB_ENV="$T/hub-env" MEMORY_HUB_NO_BUILD=1 "$HUB/hub.sh" up; }
echo unhealthy > "$T/health"
up || { cat "$T/hub.log"; fail "up does not repair a hub whose containers are unhealthy"; }
echo starting > "$T/health"
r=0; up || r=$?
[ "$r" = 7 ] && [ "$(cat "$T/health")" = starting ] || fail "up restarted containers that are not unhealthy, or lost Docker's exit status ($r, not 7)"
pass "up restarts an unhealthy hub, and passes on any other failure"

MEMORY_HUB_ENV=$T/new-env "$HUB/hub.sh" init > /dev/null
grep -qx "MEMORY_HUB_PROJECT=memory-hub-u$(id -u)" "$T/new-env" || fail "two accounts on one Docker daemon get the same project, and with it each other's data"
pass "hub.sh connect sets a machine up once, keeps the token to itself, and check finds what is broken"

# ---- the scheduled jobs -------------------------------------------------------------------------

# A clone with stand-in scripts, linked as `systemctl --user link` does. The unit's command runs as
# systemd would run it: %E is the user's configuration directory, $$ a dollar sign.
clone="$T/a clone"; units=$HOME/.config/systemd/user; mkdir -p "$clone" "$units"
for script in hub.sh try-upgrade.sh; do printf '#!/bin/sh\necho "%s $*"\n' "$script" > "$clone/$script"; chmod +x "$clone/$script"; done
runs() {
  local command
  cp "$HUB/$1" "$clone/"; ln -s "$clone/$1" "$units/$1"
  command=$(sed -n 's/^ExecStart=//p' "$units/$1" | sed "s|%E|$HOME/.config|g; s/\\\$\\\$/\$/g")
  eval "$command"
}
[ "$(runs memory-hub-pull.service)" = "hub.sh pull memory-hub" ] || fail "the daily copy does not run the hub.sh of the clone its unit is linked from"
[ "$(runs memory-hub-upgrade.service)" = "try-upgrade.sh " ] || fail "the weekly trial does not run the try-upgrade.sh of the clone its unit is linked from"
pass "the scheduled jobs run the clone their units are linked from"

# Upstream has 1.10.0 (an annotated tag) above the 1.9.0 in use; the stand-in run.sh passes only at
# the commit of that release.
new=$(printf 'b%.0s' {1..40}); try="$T/try"; mkdir -p "$try/test"
cp "$HUB/try-upgrade.sh" "$HUB/hub.sh" "$try/"; printf 'a%.0s' {1..40} > "$try/upstream-commit"
printf '#!/bin/sh\necho "{\\"version\\": \\"$(cat "%s/using")\\"}"\n' "$T" > "$T/fake/curl"
printf '#!/bin/sh\nprintf "%%s\\trefs/tags/%%s\\n" 1 v1.9.0 2 v1.10.0 %s "v1.10.0^{}"\n' "$new" > "$T/fake/git"
printf '#!/bin/sh\n[ "$("$(dirname "$0")/../hub.sh" commit)" = %s ] && [ "$MEMORY_HUB_TEST_FROM" = "%s" ] && [ ! -e "%s/broken" ] || { echo "FAIL: images"; exit 1; }\n' "$new" "$(cat "$try/upstream-commit")" "$T" > "$try/test/run.sh"
chmod +x "$T"/fake/* "$try/test/run.sh"
notice=$HOME/.local/state/memory-hub/upgrade-notice
trial() { hub "$try/try-upgrade.sh" || { cat "$T/hub.log"; fail "try-upgrade.sh"; }; }
echo 1.9.0 > "$T/using"; trial
grep -q "1.10.0 passes.*$new" "$notice" || { cat "$notice"; fail "a release that passes is not announced with its commit"; }
[ "$(cat "$try/upstream-commit")" = "$(printf 'a%.0s' {1..40})" ] || fail "the trial changed the version in use"
touch "$T/broken"; trial
grep -q '1.10.0 does not pass.*FAIL: images' "$notice" || { cat "$notice"; fail "a release that fails is not announced with the reason"; }
echo 1.10.0 > "$T/using"; trial
[ ! -e "$notice" ] || fail "the notice stays after the upgrade"
pass "the upgrade trial tests the newest release, reports it, and leaves the version in use alone"
echo "ALL PASSED"
