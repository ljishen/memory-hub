#!/usr/bin/env bash
# Test the hub with claude-mem's real client: sync, images, upgrades, backup, restore, a move to an empty hub.
# Needs Docker, and the network for the first build. Uses its own project, port, secrets and
# directories, and removes its containers and volumes; the build cache stays.
set -euo pipefail
HUB="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T=$(mktemp -d)
unset MEMORY_HUB_NO_BUILD
export MEMORY_HUB_PROJECT=memory-hub-test-$$ MEMORY_HUB_ENV=$T/env
CLIENT=$MEMORY_HUB_PROJECT-client
export MEMORY_HUB_TOKEN=from-the-shell   # the env file must win, or the clients' token is refused
cleanup() {
  "$HUB/hub.sh" compose down --volumes --rmi local > /dev/null 2>&1 || true
  docker image rm "$CLIENT" > /dev/null 2>&1 || true
  rm -rf "$T"
}
trap cleanup EXIT
quiet() { "$@" > "$T/log" 2>&1 || { tail -60 "$T/log"; "$HUB/hub.sh" compose logs --tail 40 || true; echo "FAIL: ${*#"$HUB/"}"; exit 1; }; }
clients() {
  docker run --rm --network host --user "$(id -u):$(id -g)" --env HOME=/state --env-file "$T/env" \
    --env MEMORY_HUB_PORT="$MEMORY_HUB_PORT" --volume "$state:/state" "$CLIENT" "$1" ||
    { "$HUB/hub.sh" compose logs --tail 40; exit 1; }
}

# The other machine, without ssh: rsync's remote shell runs the command here, in another home.
printf '#!/bin/sh\nshift\ncd "%s" && exec sh -c "$*"\n' "$T/hub-home" > "$T/rsh"; chmod +x "$T/rsh"
mkdir -p "$T/hub-home/.local/share/memory-hub/backups/"{.partial,2026010{2..8}-000000} "$T/pulled copies/20260101-000000"
MEMORY_HUB_BACKUPS="$T/pulled copies" RSYNC_RSH=$T/rsh "$HUB/hub.sh" pull other
pulled=$(ls -A "$T/pulled copies" | tr '\n' ' ')
[ "$pulled" = "$(printf '2026010%s-000000 ' {4..8})" ] || { echo "FAIL: pull copies the finished backups and keeps the newest 5: $pulled"; exit 1; }
echo "PASS: pull copies the finished backups and keeps the newest 5"

build_client() {
  docker build --quiet --target client-test --tag "$CLIENT" --build-arg UPSTREAM_COMMIT="$("$1/hub.sh" commit)" \
    --build-arg http_proxy --build-arg https_proxy --build-arg no_proxy "$HUB" > /dev/null
}
up() {
  quiet "$1/hub.sh" up
  curl --noproxy '*' -fsS "http://127.0.0.1:$MEMORY_HUB_PORT/version" | python3 -I -c '
import json, sys
build = json.load(sys.stdin)
if build["commit"] != sys.argv[1]: sys.exit(f"FAIL: expected {sys.argv[1]}, running {build}")
print("PASS: running hub", build)' "$("$1/hub.sh" commit)"
}

export MEMORY_HUB_PORT=${MEMORY_HUB_TEST_PORT:-18787}
"$HUB/hub.sh" init > /dev/null
cp -R "$HUB" "$T/old"
echo "${MEMORY_HUB_TEST_FROM:-38414100f849412d3cccaff466368b9335b155a8}" > "$T/old/upstream-commit"
for start in "$T/old" "$HUB"; do
  state=$(mktemp -d "$T/state.XXXXXXXX")
  export MEMORY_HUB_BACKUPS=$state-backups
  build_client "$start"
  up "$start"
  clients sync
  quiet env TZ=UTC-14 "$start/hub.sh" backup
  if [ "$start" != "$HUB" ]; then up "$HUB"; fi
  clients after-backup
  quiet "$HUB/hub.sh" compose down --volumes
  backup=$(echo "$MEMORY_HUB_BACKUPS"/[0-9]*)
  [[ ! ${backup##*/} > $(date -u +%Y%m%d-%H%M%S) ]] || { echo "FAIL: a backup made 14 hours ahead of UTC is not named by the time in UTC: ${backup##*/}"; exit 1; }
  echo "PASS: a backup is named by the time in UTC, whatever the server's time zone"
  sed 's/^MEMORY_HUB_USER_ID=.*/MEMORY_HUB_USER_ID=hub-other/' "$T/env" > "$T/other-env"
  if out=$(MEMORY_HUB_ENV=$T/other-env "$HUB/hub.sh" restore "$backup" 2>&1) || [[ $out != *"$(cat "$backup/user-id")"* ]]; then
    echo "FAIL: a restore under another user id does not stop and name the right one: $out"; exit 1; fi
  echo "PASS: a restore under another user id, whose clients would see an empty hub, stops"
  quiet "$HUB/hub.sh" restore "$backup"
  if [ "$start" != "$HUB" ]; then build_client "$HUB"; fi
  clients after-restore
  quiet "$HUB/hub.sh" compose down --volumes
done
quiet "$HUB/hub.sh" up
clients empty-hub
requeue() { CLAUDE_MEM_DATA_DIR=$state/a python3 -I "$HUB/requeue-images.py" 2>&1; }
refuses() { if out=$(requeue) || [[ $out != *"$2"* ]]; then echo "FAIL: $1: $out"; exit 1; fi; echo "PASS: $1"; }
refuses "images are not sent again while they would go to cmem.ai" "does not set CMEM_PRO_ORIGIN"
echo "CMEM_PRO_ORIGIN=http://127.0.0.1:$MEMORY_HUB_PORT" > "$state/a/.env"
echo '{"startedAt": "2026-01-01T00:00:00.000Z"}' > "$state/a/worker.pid"
refuses "nor while a worker runs that knows only the old address" "npx claude-mem restart"
rm "$state/a/worker.pid"
requeue
clients requeued
quiet "$HUB/hub.sh" backup --last
running=$("$HUB/hub.sh" compose ps --status running --services)
[ "$running" = db ] || { echo "FAIL: after the last backup before a move the hub takes no more writes: running: $running"; exit 1; }
echo "PASS: after the last backup before a move the hub takes no more writes"
echo "ALL PASSED"
